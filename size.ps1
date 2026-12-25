param(
    [string]$SrcRoot = 'src'
)

$ErrorActionPreference = 'Continue'
$out = $env:GITHUB_WORKSPACE

function Get-PESections($path) {
    $fs = [IO.File]::OpenRead($path)
    try {
        $br = New-Object IO.BinaryReader($fs)
        $fs.Position = 0x3C
        $pe = $br.ReadInt32()
        $fs.Position = $pe + 4 + 2
        $numSec = $br.ReadUInt16()
        $fs.Position = $pe + 4 + 16
        $optSize = $br.ReadUInt16()
        $fs.Position = $pe + 4 + 20 + $optSize
        $res = @()
        for ($i = 0; $i -lt $numSec; $i++) {
            $name = [Text.Encoding]::ASCII.GetString($br.ReadBytes(8)).Trim([char]0)
            $virt = $br.ReadUInt32()
            $va = $br.ReadUInt32()
            $raw = $br.ReadUInt32()
            $ptr = $br.ReadUInt32()
            $br.ReadBytes(16) | Out-Null
            $res += [pscustomobject]@{ Name = $name; RawBytes = $raw }
        }
        return $res
    } finally {
        $fs.Close()
    }
}

$lines = @()

$lines += '===== vcpkg static libs (upper bound; linker only pulls referenced objects) ====='
Get-ChildItem 'C:/vcpkg/installed/x64-windows-static/lib/*.lib' -ErrorAction SilentlyContinue |
    Sort-Object Length -Descending |
    ForEach-Object { $lines += ('{0,-32} {1,10} bytes  {2,7} MB' -f $_.Name, $_.Length, [math]::Round($_.Length / 1MB, 2)) }

$lines += ''
$lines += '===== build (symbols kept for bloat; strip has almost no effect, see M0 run) ====='
$env:CARGO_PROFILE_RELEASE_STRIP = 'false'
Push-Location $SrcRoot
cargo build --release --locked --features headless --bin rustdesk 2>&1 | Tee-Object -FilePath (Join-Path $out 'build-unstripped.log') | Select-Object -Last 3
$code = $LASTEXITCODE
Pop-Location
if ($code -ne 0) {
    $lines += 'build FAILED'
    $lines | Set-Content (Join-Path $out 'size-report.txt')
    exit 1
}

$exe = Join-Path $SrcRoot 'target/release/rustdesk.exe'
$lines += ('rustdesk.exe bytes: ' + (Get-Item $exe).Length)
$lines += ('rustdesk.exe MB: ' + [math]::Round((Get-Item $exe).Length / 1MB, 2))

$lines += ''
$lines += '===== PE sections ====='
Get-PESections $exe | Sort-Object RawBytes -Descending | ForEach-Object {
    $lines += ('{0,-10} {1,10} bytes  {2,7} MB' -f $_.Name, $_.RawBytes, [math]::Round($_.RawBytes / 1MB, 2))
}

$lines += ''
$lines += '===== cargo bloat --crates (bin rustdesk) ====='
Push-Location $SrcRoot
cargo bloat --release --locked --features headless --bin rustdesk -n 70 --crates 2>&1 | Tee-Object -FilePath (Join-Path $out 'bloat-crates.txt') | Out-Null

$lines += ''
$lines += '===== cargo bloat --symbols (bin rustdesk) ====='
cargo bloat --release --locked --features headless --bin rustdesk -n 300 --symbols 2>&1 | Tee-Object -FilePath (Join-Path $out 'bloat-symbols.txt') | Out-Null
Remove-Item Env:\CARGO_PROFILE_RELEASE_STRIP
Pop-Location

$crates = Get-Content (Join-Path $out 'bloat-crates.txt') -ErrorAction SilentlyContinue
$crates | Where-Object { $_ -match '^\s*[\d.]+%' -or $_ -match 'smaller crates|Total' } | ForEach-Object { $lines += $_ }

$lines += ''
$lines += '===== top symbols ====='
$sym = Get-Content (Join-Path $out 'bloat-symbols.txt') -ErrorAction SilentlyContinue
$sym | Where-Object { $_ -match '^\s*[\d.]+%' } | Select-Object -First 80 | ForEach-Object { $lines += $_ }

$lines += ''
$lines += '===== symbol size by group (top 300 symbols) ====='
$rows = @()
foreach ($l in $sym) {
    if ($l -match '^\s*([\d.]+)%\s+([\d.]+)%\s+([\d.]+)(B|KiB|MiB|GiB)\s+(\S*)\s+(.+)$') {
        $val = [double]$Matches[3]
        $unit = $Matches[4]
        switch ($unit) {
            'KiB' { $val = $val * 1KB }
            'MiB' { $val = $val * 1MB }
            'GiB' { $val = $val * 1GB }
        }
        $rows += [pscustomobject]@{ Bytes = $val; Crate = $Matches[5]; Name = $Matches[6].Trim() }
    }
}
$groups = @(
    @{ Name = 'aom (AV1)'; Pattern = '^(aom|aom_|av1_)' },
    @{ Name = 'libvpx (VP8/VP9)'; Pattern = '^(vpx|vp8|vp9)_' },
    @{ Name = 'libyuv'; Pattern = '^(I420|I422|I444|ARGB|NV12|YUY2|RGB24|RGB565|Planar|ScalePlane|ScaleFilter|ScaleRow|LIBYUV|MaskCrc|yuv)' },
    @{ Name = 'opus'; Pattern = '^(opus_|silk_|celt_)' },
    @{ Name = 'libsodium'; Pattern = '^(crypto_|randombytes|sodium_|scalarmult|secretbox|box_|ge25519|fe25519|sc25519)' },
    @{ Name = 'C++ (libwebm/tfc)'; Pattern = '^(mkv|libwebm|_ZN|_Z)' }
)
foreach ($g in $groups) {
    $sel = $rows | Where-Object { $_.Name -match $g.Pattern }
    $sum = ($sel | Measure-Object Bytes -Sum).Sum
    if (-not $sum) { $sum = 0 }
    $lines += ('{0,-24} symbols={1,3}  sum={2,10} bytes  {3,7} MB' -f $g.Name, $sel.Count, [math]::Round($sum), [math]::Round($sum / 1MB, 2))
}

$lines += ''
$lines += '===== per-crate sum (from top 300 symbols) ====='
$rows | Group-Object Crate | ForEach-Object {
    [pscustomobject]@{ Crate = $_.Name; Bytes = ($_.Group | Measure-Object Bytes -Sum).Sum; N = $_.Count }
} | Sort-Object Bytes -Descending | Select-Object -First 25 | ForEach-Object {
    $lines += ('{0,-28} symbols={1,3}  {2,7} MB' -f $_.Crate, $_.N, [math]::Round($_.Bytes / 1MB, 2))
}

$lines += ''
$lines += '===== rustdesk own-crate module split (from top 300 symbols) ====='
$own = $rows | Where-Object { $_.Crate -eq 'rustdesk' }
$mods = @(
    @{ Name = 'client (control side)'; Pattern = 'client::' },
    @{ Name = 'server'; Pattern = 'server::' },
    @{ Name = 'ui / ui_session / ui_interface'; Pattern = 'ui' },
    @{ Name = 'tray'; Pattern = 'tray' },
    @{ Name = 'flutter'; Pattern = 'flutter' },
    @{ Name = 'common'; Pattern = 'common::' },
    @{ Name = 'rendezvous'; Pattern = 'rendezvous' }
)
foreach ($m in $mods) {
    $sel = $own | Where-Object { $_.Name -match $m.Pattern }
    $sum = ($sel | Measure-Object Bytes -Sum).Sum
    if (-not $sum) { $sum = 0 }
    $lines += ('{0,-34} symbols={1,3}  {2,7} MB' -f $m.Name, $sel.Count, [math]::Round($sum / 1MB, 2))
}

$lines += ''
$lines += '===== SUMMARY ====='
$lines | Set-Content (Join-Path $out 'size-report.txt')
$lines | Select-Object -Last 130
exit 0
