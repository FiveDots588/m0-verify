param([string]$SrcRoot = 'src')

$ErrorActionPreference = 'Continue'
$script:fails = @()

function Check([string]$name, [bool]$cond, [string]$detail) {
    if ($cond) { Write-Host "PASS  $name :: $detail" } else { Write-Host "FAIL  $name :: $detail"; $script:fails += $name }
}

$rel = Join-Path $SrcRoot 'target\release'
$exe = Join-Path $rel 'rustdesk.exe'
$instDir = 'C:\Program Files\RustDesk'

Write-Host "===== 1. build output shape ====="
$topFiles = @(Get-ChildItem $rel -File -ErrorAction SilentlyContinue | ForEach-Object { $_.Name })
$topDirs = @(Get-ChildItem $rel -Directory -ErrorAction SilentlyContinue | ForEach-Object { $_.Name })
Write-Host ("top-level files: " + ($topFiles -join ', '))
Write-Host ("top-level dirs : " + ($topDirs -join ', '))
Check 'exe-present' (Test-Path $exe) $exe
Check 'no-data-dir-in-build' (-not (Test-Path (Join-Path $rel 'data'))) 'data/ absent'
Check 'no-sciter-dll-in-build' (-not (Test-Path (Join-Path $rel 'sciter.dll'))) 'sciter.dll absent'
$dllNote = if (Test-Path (Join-Path $rel 'librustdesk.dll')) { 'present (cargo cdylib byproduct, exe does not need it - see check exe-runs-without-siblings)' } else { 'absent' }
Write-Host ("INFO  librustdesk.dll : " + $dllNote)
if (Test-Path $exe) {
    $size = (Get-Item $exe).Length
    Check 'exe-size' ($size -gt 10MB) ("{0:N1} MB" -f ($size / 1MB))
}

Write-Host "===== 2. exe runs from build dir ====="
$ver = (& $exe --version 2>&1 | Out-String).Trim()
Write-Host "version output: $ver (exit=$LASTEXITCODE)"
Check 'version-runs' (($LASTEXITCODE -eq 0) -and ($ver.Length -gt 0)) "exit=$LASTEXITCODE"
$gid = (& $exe --get-id 2>&1 | Out-String).Trim()
Write-Host "get-id output: $gid (exit=$LASTEXITCODE)"
Check 'get-id-runs' ($LASTEXITCODE -eq 0) "exit=$LASTEXITCODE"

Write-Host "===== 3. registry footprint before install ====="
function GetArpEntries {
    $p = @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
    )
    @(Get-ItemProperty $p -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName -match 'RustDesk' })
}
$arp = GetArpEntries
$arpDetail = 'none'
if ($arp.Count -gt 0) { $arpDetail = ($arp.DisplayName -join ',') }
Check 'no-arp-entry-before-install' ($arp.Count -eq 0) $arpDetail

Write-Host "===== 4. deploy as single exe under Program Files (no registry write) ====="
New-Item -ItemType Directory -Force -Path $instDir | Out-Null
Copy-Item $exe (Join-Path $instDir 'rustdesk.exe') -Force
$instFiles = @(Get-ChildItem $instDir -File | ForEach-Object { $_.Name })
$instDirs = @(Get-ChildItem $instDir -Directory | ForEach-Object { $_.Name })
Write-Host ("install dir files: " + ($instFiles -join ', '))
Write-Host ("install dir dirs : " + ($instDirs -join ', '))
Check 'install-dir-only-exe' ((($instFiles | Where-Object { $_ -ne 'rustdesk.exe' }).Count -eq 0) -and ($instDirs.Count -eq 0)) ($instFiles -join ',')

$v2 = (& (Join-Path $instDir 'rustdesk.exe') --version 2>&1 | Out-String).Trim()
Write-Host "installed exe version: $v2 (exit=$LASTEXITCODE)"
Check 'exe-runs-without-siblings' (($LASTEXITCODE -eq 0) -and ($v2.Length -gt 0)) "exit=$LASTEXITCODE"

$pw = 'M0Throwaway!2026'
$p = Start-Process -FilePath (Join-Path $instDir 'rustdesk.exe') -ArgumentList '--password', $pw -Wait -PassThru -NoNewWindow
Write-Host "password cmd exit=$($p.ExitCode)"
Check 'password-command-accepted' ($p.ExitCode -eq 0) "exit=$($p.ExitCode)"

$cfgRoots = @('C:\ProgramData', 'C:\Users', 'C:\Windows\System32\config\systemprofile', 'C:\Windows\ServiceProfiles')
$cfgs = @()
foreach ($r in $cfgRoots) {
    $cfgs += @(Get-ChildItem $r -Recurse -Filter 'RustDesk*.toml' -ErrorAction SilentlyContinue | Where-Object { $_.FullName -match 'RustDesk' })
}
$cfgs = @($cfgs | Sort-Object FullName -Unique)
Write-Host ("toml files found: " + $cfgs.Count)
foreach ($c in $cfgs) { Write-Host ("  " + $c.FullName + "  (" + $c.Length + " bytes)") }
$cfgHit = $null
foreach ($c in $cfgs) {
    $hit = Select-String -Path $c.FullName -Pattern '^\s*password\s*=' -ErrorAction SilentlyContinue
    if ($hit) { $cfgHit = $c.FullName; break }
}
$pwDetail = if ($cfgHit) { $cfgHit } else { 'no toml contains a password key' }
Check 'password-persisted' ([bool]$cfgHit) $pwDetail

$arp = GetArpEntries
$arpDetail = 'none'
if ($arp.Count -gt 0) { $arpDetail = ($arp.DisplayName -join ',') }
Check 'no-arp-entry-after-deploy' ($arp.Count -eq 0) $arpDetail
$arpKey = @(Get-ChildItem 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall' -ErrorAction SilentlyContinue | Where-Object { $_.PSChildName -match 'RustDesk' })
Check 'no-arp-subkey' ($arpKey.Count -eq 0) ($arpKey.PSChildName -join ',')

Write-Host "===== 5. system service: running, no window, no --tray ====="
& sc.exe stop RustDesk | Out-Null
& sc.exe delete RustDesk | Out-Null
& sc.exe create RustDesk binPath= '"C:\Program Files\RustDesk\rustdesk.exe" --service' start= auto DisplayName= 'RustDesk Service' | Out-Null
& sc.exe start RustDesk | Out-Null
Start-Sleep -Seconds 15
(& sc.exe query RustDesk | Out-String).Trim() | Write-Host
$svc = Get-Service -Name RustDesk -ErrorAction SilentlyContinue
$svcDetail = if ($svc) { [string]$svc.Status } else { 'missing' }
Check 'service-running' ([bool]($svc -and $svc.Status -eq 'Running')) $svcDetail

Start-Sleep -Seconds 5
$procs = @(Get-CimInstance Win32_Process -Filter "Name='rustdesk.exe'" -ErrorAction SilentlyContinue)
Write-Host ("rustdesk.exe process count: " + $procs.Count)
foreach ($pr in $procs) { Write-Host ("  pid=" + $pr.ProcessId + " sid=" + $pr.SessionId + " cmd=" + $pr.CommandLine) }
Check 'service-process-exists' ($procs.Count -ge 1) "$($procs.Count) process(es)"
$svcProc = @($procs | Where-Object { $_.CommandLine -match '--service' })
Check 'service-process-session0' ($svcProc.Count -ge 1) "service procs=$($svcProc.Count)"
$tray = @($procs | Where-Object { $_.CommandLine -match '--tray' })
Check 'no-tray-process' ($tray.Count -eq 0) "tray procs=$($tray.Count)"

$gui = @(Get-Process -Name rustdesk -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowHandle -ne 0 })
foreach ($g in $gui) { Write-Host ("  window: pid=" + $g.Id + " hwnd=" + $g.MainWindowHandle + " title=" + $g.MainWindowTitle) }
$guiDetail = if ($gui.Count -eq 0) { 'all MainWindowHandle=0' } else { "windowed procs=$($gui.Count)" }
Check 'no-visible-window' ($gui.Count -eq 0) $guiDetail

$sciterLoaded = @()
$modCount = 0
foreach ($pr in $procs) {
    $m = @(Get-Process -Id $pr.ProcessId -Module -ErrorAction SilentlyContinue)
    $modCount += $m.Count
    $s = @($m | Where-Object { $_.ModuleName -match 'sciter' })
    if ($s.Count -gt 0) { $sciterLoaded += "$($pr.ProcessId):$($s.ModuleName -join ',')" }
}
Write-Host ("loaded module count (sum): " + $modCount)
$scDetail = if ($sciterLoaded.Count -eq 0) { 'no sciter module' } else { $sciterLoaded -join ';' }
Check 'no-sciter-module-loaded' ($sciterLoaded.Count -eq 0) $scDetail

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
