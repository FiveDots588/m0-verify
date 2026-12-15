param([string]$SrcRoot = 'src')

$ErrorActionPreference = 'Continue'
$script:fails = @()

function Check([string]$name, [bool]$cond, [string]$detail) {
    if ($cond) { Write-Host "PASS  $name :: $detail" } else { Write-Host "FAIL  $name :: $detail"; $script:fails += $name }
}

$rel = Join-Path $SrcRoot 'target\release'
$exe = Join-Path $rel 'rustdesk.exe'

Write-Host "===== 1. product shape ====="
$topFiles = @(Get-ChildItem $rel -File -ErrorAction SilentlyContinue | ForEach-Object { $_.Name })
$topDirs = @(Get-ChildItem $rel -Directory -ErrorAction SilentlyContinue | ForEach-Object { $_.Name })
Write-Host ("top-level files: " + ($topFiles -join ', '))
Write-Host ("top-level dirs : " + ($topDirs -join ', '))
Check 'exe-present' (Test-Path $exe) $exe
Check 'only-rustdesk-exe' ((($topFiles | Where-Object { $_ -ne 'rustdesk.exe' }).Count) -eq 0) ($topFiles -join ',')
Check 'no-librustdesk-dll' (-not (Test-Path (Join-Path $rel 'librustdesk.dll'))) 'librustdesk.dll absent'
Check 'no-data-dir' (-not (Test-Path (Join-Path $rel 'data'))) 'data/ absent'
Check 'no-sciter-dll' (-not (Test-Path (Join-Path $rel 'sciter.dll'))) 'sciter.dll absent'
if (Test-Path $exe) {
    $size = (Get-Item $exe).Length
    Check 'exe-size' ($size -gt 10MB) ("{0:N1} MB" -f ($size / 1MB))
}

Write-Host "===== 2. exe runs standalone (no sciter.dll / data/ next to it) ====="
$ver = (& $exe --version 2>&1 | Out-String).Trim()
Write-Host "version output: $ver (exit=$LASTEXITCODE)"
Check 'version-runs' (($LASTEXITCODE -eq 0) -and ($ver.Length -gt 0)) "exit=$LASTEXITCODE"
$gid = (& $exe --get-id 2>&1 | Out-String).Trim()
Write-Host "get-id output: $gid (exit=$LASTEXITCODE)"
Check 'get-id-runs' ($LASTEXITCODE -eq 0) "exit=$LASTEXITCODE"

Write-Host "===== 3. registry footprint before service install ====="
function GetArpEntries {
    $p = @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
    )
    @(Get-ItemProperty $p -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName -match 'RustDesk' })
}
$arp = GetArpEntries
Check 'no-arp-entry-before' ($arp.Count -eq 0) (if ($arp.Count -eq 0) { 'none' } else { ($arp.DisplayName -join ',') })

Write-Host "===== 4. copy to Program Files and probe is_installed() ====="
$instDir = 'C:\Program Files\RustDesk'
New-Item -ItemType Directory -Force -Path $instDir | Out-Null
Copy-Item $exe (Join-Path $instDir 'rustdesk.exe') -Force
Get-ChildItem $instDir | ForEach-Object { Write-Host ("installed file: " + $_.Name) }
Check 'installed-dir-only-exe' ((@(Get-ChildItem $instDir -File).Count) -eq 1) 'exe only in install dir'

$pw = 'M0Throwaway!2026'
$p = Start-Process -FilePath (Join-Path $instDir 'rustdesk.exe') -ArgumentList '--password', $pw -Wait -PassThru -NoNewWindow
Write-Host "password cmd exit=$($p.ExitCode)"
Check 'password-accepted' ($p.ExitCode -eq 0) "exit=$($p.ExitCode)"

$cfgs = @()
$cfgs += @(Get-ChildItem 'C:\ProgramData\RustDesk' -Recurse -Filter 'RustDesk*.toml' -ErrorAction SilentlyContinue)
$cfgs += @(Get-ChildItem 'C:\Users' -Recurse -Depth 6 -Filter 'RustDesk*.toml' -ErrorAction SilentlyContinue)
$cfgs += @(Get-ChildItem 'C:\Windows\ServiceProfiles' -Recurse -Filter 'RustDesk*.toml' -ErrorAction SilentlyContinue)
$cfgHit = $false
foreach ($c in $cfgs) {
    $hit = Select-String -Path $c.FullName -Pattern '^\s*password\s*=' -ErrorAction SilentlyContinue
    if ($hit) { $cfgHit = $true; Write-Host ("password written to: " + $c.FullName) }
}
Check 'password-persisted' $cfgHit 'password key found in a RustDesk toml'

$arp = GetArpEntries
Check 'no-arp-entry-after-install' ($arp.Count -eq 0) (if ($arp.Count -eq 0) { 'none' } else { ($arp.DisplayName -join ',') })

Write-Host "===== 5. system service, no window, no --tray ====="
& sc.exe stop RustDesk | Out-Null
& sc.exe delete RustDesk | Out-Null
& sc.exe create RustDesk binPath= '"C:\Program Files\RustDesk\rustdesk.exe" --service' start= auto DisplayName= 'RustDesk Service' | Out-Null
& sc.exe start RustDesk | Out-Null
Start-Sleep -Seconds 15
& sc.exe query RustDesk | Out-String | Write-Host
$svc = Get-Service -Name RustDesk -ErrorAction SilentlyContinue
Check 'service-running' ($svc -and $svc.Status -eq 'Running') (if ($svc) { [string]$svc.Status } else { 'missing' })

Start-Sleep -Seconds 5
$procs = @(Get-CimInstance Win32_Process -Filter "Name='rustdesk.exe'" -ErrorAction SilentlyContinue)
Write-Host ("rustdesk.exe process count: " + $procs.Count)
foreach ($pr in $procs) { Write-Host ("pid=" + $pr.ProcessId + " sid=" + $pr.SessionId + " cmd=" + $pr.CommandLine) }
Check 'service-process-exists' ($procs.Count -ge 1) "$($procs.Count) process(es)"
$tray = @($procs | Where-Object { $_.CommandLine -match '--tray' })
Check 'no-tray-process' ($tray.Count -eq 0) "tray procs=$($tray.Count)"

$gui = @(Get-Process -Name rustdesk -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowHandle -ne 0 })
foreach ($g in $gui) { Write-Host ("window: pid=" + $g.Id + " hwnd=" + $g.MainWindowHandle + " title=" + $g.MainWindowTitle) }
Check 'no-visible-window' ($gui.Count -eq 0) "windowed procs=$($gui.Count)"

$sciterLoaded = @()
foreach ($pr in $procs) {
    $m = @(Get-Process -Id $pr.ProcessId -Module -ErrorAction SilentlyContinue | Where-Object { $_.ModuleName -match 'sciter' })
    if ($m.Count -gt 0) { $sciterLoaded += "$($pr.ProcessId):$($m.ModuleName -join ',')" }
}
Check 'no-sciter-module-loaded' ($sciterLoaded.Count -eq 0) (if ($sciterLoaded.Count -eq 0) { 'none' } else { $sciterLoaded -join ';' })

$mods = @()
foreach ($pr in $procs) { $mods += @(Get-Process -Id $pr.ProcessId -Module -ErrorAction SilentlyContinue | ForEach-Object { $_.ModuleName }) }
Write-Host ("loaded module count: " + (@($mods | Select-Object -Unique).Count))

Write-Host "===== 6. cleanup ====="
& sc.exe stop RustDesk | Out-Null
Start-Sleep -Seconds 3
& sc.exe delete RustDesk | Out-Null
Get-Process -Name rustdesk -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue

Write-Host "===== SUMMARY ====="
if ($script:fails.Count -eq 0) {
    Write-Host 'ALL CHECKS PASSED'
    exit 0
} else {
    Write-Host ("FAILED: " + ($script:fails -join ', '))
    exit 1
}
