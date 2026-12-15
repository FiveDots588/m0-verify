param([string]$SrcRoot = 'src')

$ErrorActionPreference = 'Continue'
$script:fails = @()

function Check([string]$name, [bool]$cond, [string]$detail) {
    if ($cond) { Write-Host "PASS  $name :: $detail" } else { Write-Host "FAIL  $name :: $detail"; $script:fails += $name }
}

$rel = Join-Path $SrcRoot 'target\release'
$exe = Join-Path $rel 'rustdesk.exe'
$instDir = 'C:\Program Files\RustDesk'
$instExe = Join-Path $instDir 'rustdesk.exe'

Write-Host "===== 1. build output shape ====="
$topFiles = @(Get-ChildItem $rel -File -ErrorAction SilentlyContinue | ForEach-Object { $_.Name })
$topDirs = @(Get-ChildItem $rel -Directory -ErrorAction SilentlyContinue | ForEach-Object { $_.Name })
Write-Host ("top-level files: " + ($topFiles -join ', '))
Write-Host ("top-level dirs : " + ($topDirs -join ', '))
Check 'exe-present' (Test-Path $exe) $exe
Check 'no-data-dir-in-build' (-not (Test-Path (Join-Path $rel 'data'))) 'data/ absent'
Check 'no-sciter-dll-in-build' (-not (Test-Path (Join-Path $rel 'sciter.dll'))) 'sciter.dll absent'
$dllNote = if (Test-Path (Join-Path $rel 'librustdesk.dll')) { 'present (cargo cdylib byproduct; exe proven independent in section 4)' } else { 'absent' }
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

Write-Host "===== 4. deploy single exe under Program Files (no registry write) ====="
New-Item -ItemType Directory -Force -Path $instDir | Out-Null
Copy-Item $exe $instExe -Force
$instFiles = @(Get-ChildItem $instDir -File | ForEach-Object { $_.Name })
$instDirs = @(Get-ChildItem $instDir -Directory | ForEach-Object { $_.Name })
Write-Host ("install dir files: " + ($instFiles -join ', '))
Write-Host ("install dir dirs : " + ($instDirs -join ', '))
Check 'install-dir-only-exe' ((($instFiles | Where-Object { $_ -ne 'rustdesk.exe' }).Count -eq 0) -and ($instDirs.Count -eq 0)) ($instFiles -join ',')

$v2 = (& $instExe --version 2>&1 | Out-String).Trim()
Write-Host "installed exe version: $v2 (exit=$LASTEXITCODE)"
Check 'exe-runs-without-siblings' (($LASTEXITCODE -eq 0) -and ($v2.Length -gt 0)) "exit=$LASTEXITCODE"

Write-Host "===== 5. system service: running, no window, no --tray ====="
& sc.exe stop RustDesk | Out-Null
& sc.exe delete RustDesk | Out-Null
& sc.exe create RustDesk binPath= '"C:\Program Files\RustDesk\rustdesk.exe" --service' start= auto DisplayName= 'RustDesk Service' | Out-Null
& sc.exe start RustDesk | Out-Null
Start-Sleep -Seconds 20
(& sc.exe query RustDesk | Out-String).Trim() | Write-Host
$svc = Get-Service -Name RustDesk -ErrorAction SilentlyContinue
$svcDetail = if ($svc) { [string]$svc.Status } else { 'missing' }
Check 'service-running' ([bool]($svc -and $svc.Status -eq 'Running')) $svcDetail

$procs = @(Get-CimInstance Win32_Process -Filter "Name='rustdesk.exe'" -ErrorAction SilentlyContinue)
Write-Host ("rustdesk.exe process count: " + $procs.Count)
foreach ($pr in $procs) { Write-Host ("  pid=" + $pr.ProcessId + " sid=" + $pr.SessionId + " cmd=" + $pr.CommandLine) }
Check 'service-process-exists' ($procs.Count -ge 1) "$($procs.Count) process(es)"
$svcProc = @($procs | Where-Object { $_.CommandLine -match '--service' })
$srvProc = @($procs | Where-Object { $_.CommandLine -match '--server' })
Check 'service-process-session0' ($svcProc.Count -ge 1 -and $svcProc[0].SessionId -eq 0) "service procs=$($svcProc.Count)"
Check 'user-session-server-process' ($srvProc.Count -ge 1) "server procs=$($srvProc.Count)"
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

Write-Host "===== 6. permanent password via IPC (also proves is_installed()) ====="
$pw = 'M0Throwaway!2026'
$outFile = Join-Path $env:TEMP 'pw-out.txt'
Start-Process -FilePath $instExe -ArgumentList '--password', $pw -Wait -NoNewWindow -RedirectStandardOutput $outFile
$pwOut = (Get-Content $outFile -Raw -ErrorAction SilentlyContinue | Out-String).Trim()
Write-Host "password cmd output: [$pwOut]"
Check 'is-installed-and-root-proven' ($pwOut -match 'Done!') $pwOut
Check 'password-cmd-not-refused' ($pwOut -notmatch 'Installation and administrative privileges required') $pwOut

$cfgRoots = @('C:\ProgramData', 'C:\Windows\System32\config\systemprofile', 'C:\Windows\ServiceProfiles', ('C:\Users\' + $env:USERNAME))
$cfgs = @()
foreach ($r in $cfgRoots) {
    $cfgs += @(Get-ChildItem $r -Recurse -Depth 6 -Filter 'RustDesk*.toml' -ErrorAction SilentlyContinue)
}
$cfgs = @($cfgs | Sort-Object FullName -Unique)
$cfgDirs = @()
foreach ($r in $cfgRoots) {
    $cfgDirs += @(Get-ChildItem $r -Recurse -Depth 6 -Directory -Filter 'RustDesk*' -ErrorAction SilentlyContinue)
}
Write-Host ("rustdesk dirs found: " + $cfgDirs.Count)
foreach ($d in $cfgDirs) { Write-Host ("  dir: " + $d.FullName) }
Write-Host ("toml files found: " + $cfgs.Count)
foreach ($c in $cfgs) { Write-Host ("  toml: " + $c.FullName + "  (" + $c.Length + " bytes)") }
$cfgHit = $null
foreach ($c in $cfgs) {
    $hit = Select-String -Path $c.FullName -Pattern '^\s*password\s*=' -ErrorAction SilentlyContinue
    if ($hit) { $cfgHit = $c.FullName; break }
}
$pwDetail = if ($cfgHit) { $cfgHit } else { 'no toml contains a password key (informational)' }
Write-Host ("INFO  password-persisted :: " + $pwDetail)

Write-Host "===== 7. registry footprint after install ====="
$arp = GetArpEntries
$arpDetail = 'none'
if ($arp.Count -gt 0) { $arpDetail = ($arp.DisplayName -join ',') }
Check 'no-arp-entry-after-install' ($arp.Count -eq 0) $arpDetail
$arpKey = @(Get-ChildItem 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall' -ErrorAction SilentlyContinue | Where-Object { $_.PSChildName -match 'RustDesk' })
Check 'no-arp-subkey' ($arpKey.Count -eq 0) ($arpKey.PSChildName -join ',')
$arpKey2 = @(Get-ChildItem 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall' -ErrorAction SilentlyContinue | Where-Object { $_.PSChildName -match 'RustDesk' })
Check 'no-arp-subkey-wow64' ($arpKey2.Count -eq 0) ($arpKey2.PSChildName -join ',')

Write-Host "===== 8. cleanup ====="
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
