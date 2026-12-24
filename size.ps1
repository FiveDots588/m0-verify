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

$exe = Join-Path $SrcRoot 'target/release/rustdesk.exe'
$lines = @()
$lines += '===== exe size ====='
$lines += ('rustdesk.exe bytes: ' + (Get-Item $exe).Length)
$lines += ('rustdesk.exe MB: ' + [math]::Round((Get-Item $exe).Length / 1MB, 2))

$lines += ''
$lines += '===== PE sections (stripped build) ====='
Get-PESections $exe | Sort-Object RawBytes -Descending | ForEach-Object {
    $lines += ('{0,-10} {1,10} bytes  {2,7} MB' -f $_.Name, $_.RawBytes, [math]::Round($_.RawBytes / 1MB, 2))
}

$lines += ''
$lines += '===== vcpkg static libs (upper bound, linker only pulls used objects) ====='
Get-ChildItem 'C:/vcpkg/installed/x64-windows-static/lib/*.lib' -ErrorAction SilentlyContinue |
    Sort-Object Length -Descending |
    ForEach-Object { $lines += ('{0,-32} {1,10} bytes  {2,7} MB' -f $_.Name, $_.Length, [math]::Round($_.Length / 1MB, 2)) }

$lines += ''
$lines += '===== unstripped rebuild for symbol analysis ====='
$env:CARGO_PROFILE_RELEASE_STRIP = 'false'
Push-Location $SrcRoot
cargo build --release --locked --features headless 2>&1 | Tee-Object -FilePath (Join-Path $out 'build-unstripped.log') | Select-Object -Last 5
$code = $LASTEXITCODE
Pop-Location
Remove-Item Env:\CARGO_PROFILE_RELEASE_STRIP
if ($code -ne 0) {
    $lines += 'unstripped build FAILED'
    $lines | Set-Content (Join-Path $out 'size-report.txt')
    exit 1
}

$un = Join-Path $SrcRoot 'target/release/rustdesk.exe'
$lines += ('unstripped bytes: ' + (Get-Item $un).Length)
Copy-Item $un (Join-Path $out 'rustdesk-unstripped.exe') -Force

$lines += ''
$lines += '===== PE sections (unstripped) ====='
Get-PESections $un | Sort-Object RawBytes -Descending | ForEach-Object {
    $lines += ('{0,-10} {1,10} bytes  {2,7} MB' -f $_.Name, $_.RawBytes, [math]::Round($_.RawBytes / 1MB, 2))
}

$lines += ''
$lines += '===== cargo-bloat --crates ====='
Push-Location $SrcRoot
$env:CARGO_PROFILE_RELEASE_STRIP = 'false'
cargo bloat --release --locked --features headless -n 70 --crates 2>&1 | Tee-Object -FilePath (Join-Path $out 'bloat-crates.txt') | Out-Null
$lines += (Get-Content (Join-Path $out 'bloat-crates.txt') -ErrorAction SilentlyContinue)

$lines += ''
$lines += '===== cargo-bloat --symbols (top 200) ====='
cargo bloat --release --locked --features headless -n 200 --symbols 2>&1 | Tee-Object -FilePath (Join-Path $out 'bloat-symbols.txt') | Out-Null
Remove-Item Env:\CARGO_PROFILE_RELEASE_STRIP
Pop-Location

$sym = Get-Content (Join-Path $out 'bloat-symbols.txt') -ErrorAction SilentlyContinue
$lines += ($sym | Select-Object -First 60)

$lines += ''
$lines += '===== symbol groups by C prefix (from top 200 symbols) ====='
$groups = @(
    @{ Name = 'aom (AV1)'; Pattern = '^aom_' },
    @{ Name = 'libvpx (VP8/VP9)'; Pattern = '^(vpx|vp8|vp9)_' },
    @{ Name = 'libyuv'; Pattern = '^(I420|I422|I444|ARGB|NV12|YUY2|RGB24|PlanarYUV|ScalePlane|ScaleFilter|LIBYUV|yuv)' },
    @{ Name = 'opus'; Pattern = '^(opus_|silk_|celt_)' },
    @{ Name = 'libsodium'; Pattern = '^(crypto_|randombytes|sodium_|scalarmult|secretbox|box_)' }
)
foreach ($g in $groups) {
    $sum = 0
    $cnt = 0
    foreach ($l in $sym) {
        if ($l -match '^\s*[\d.]+%\s+([\d.]+)(B|KiB|MiB|GiB)\s+(\S+)') {
            $val = [double]$Matches[1]
            $unit = $Matches[2]
            $name = $Matches[3]
            if ($name -match $g.Pattern) {
                switch ($unit) {
                    'B' { $sum += $val }
                    'KiB' { $sum += $val * 1KB }
                    'MiB' { $sum += $val * 1MB }
                    'GiB' { $sum += $val * 1GB }
                }
                $cnt++
            }
        }
    }
    $lines += ('{0,-22} symbols={1,3}  sum={2,10} bytes  {3,7} MB' -f $g.Name, $cnt, [math]::Round($sum), [math]::Round($sum / 1MB, 2))
}

$lines += ''
$lines += '===== SUMMARY ====='
$lines | Set-Content (Join-Path $out 'size-report.txt')
$lines | Select-Object -Last 40
exit 0
