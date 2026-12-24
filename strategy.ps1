param(
    [string]$SrcRoot = 'src',
    [string]$ApiRoot = 'api',
    [string]$ClientId = '778899123',
    [string]$ApiBase = 'http://127.0.0.1:21114',
    [string]$AdminPwd = 'Strategy!Test123'
)

$ErrorActionPreference = 'Continue'
$out = $env:GITHUB_WORKSPACE
$fails = @()
$evidence = @()

function Check([string]$name, [bool]$cond, [string]$detail) {
    if ($cond) { Write-Host "PASS  $name :: $detail"; $script:evidence += "PASS  $name :: $detail" }
    else { Write-Host "FAIL  $name :: $detail"; $script:evidence += "FAIL  $name :: $detail"; $script:fails += $name }
}
function Log([string]$msg) { Write-Host $msg; $script:evidence += $msg }

function PostJson([string]$path, $body, [string]$token) {
    $h = @{}
    if ($token) { $h['api-token'] = $token }
    return Invoke-RestMethod -Uri "$ApiBase$path" -Method Post -ContentType 'application/json' -Body ($body | ConvertTo-Json -Depth 6 -Compress) -Headers $h -TimeoutSec 30
}
function GetJson([string]$path, [string]$token) {
    $h = @{}
    if ($token) { $h['api-token'] = $token }
    return Invoke-RestMethod -Uri "$ApiBase$path" -Method Get -Headers $h -TimeoutSec 30
}

# ---------- 1. deploy client exe (is_installed() == exe under Program Files) ----------
$rel = Join-Path $SrcRoot 'target\release'
$instDir = 'C:\Program Files\RustDesk'
$instExe = Join-Path $instDir 'rustdesk.exe'
New-Item -ItemType Directory -Force -Path $instDir | Out-Null
Copy-Item (Join-Path $rel 'rustdesk.exe') $instExe -Force
# hbbs and the client share %APPDATA%\RustDesk, so wipe it before anything starts
Remove-Item (Join-Path $env:APPDATA 'RustDesk') -Recurse -Force -ErrorAction SilentlyContinue
Log ("client exe: " + (Get-Item $instExe).Length + " bytes")

# ---------- 2. api server ----------
$apiExe = Join-Path (Resolve-Path $ApiRoot) 'rustdesk-api.exe'
$apiDir = (Resolve-Path $ApiRoot).Path
$apiLog = Join-Path $out 'api-out.log'
Remove-Item (Join-Path $apiDir 'data\rustdesk.db') -ErrorAction SilentlyContinue
$api = Start-Process -FilePath $apiExe -WorkingDirectory $apiDir -RedirectStandardOutput $apiLog -RedirectStandardError (Join-Path $out 'api-err.log') -PassThru
$ok = $false
for ($i = 0; $i -lt 60; $i++) {
    Start-Sleep -Seconds 1
    try { $v = Invoke-RestMethod -Uri "$ApiBase/api/version" -TimeoutSec 3; $ok = $true; break } catch { }
}
Check 'api-started' $ok ("/api/version reachable=" + $ok)
if ($ok) { Log ("api version response: " + ($v | ConvertTo-Json -Compress)) }
if (-not $ok) { Log ((Get-Content $apiLog -Tail 30) -join "`n"); exit 1 }

# deterministic admin password (initial one is random and only printed to the api log)
$api.Kill()
$api.WaitForExit(10000) | Out-Null
$resetLog = Join-Path $out 'reset-pwd.log'
$r = Start-Process -FilePath $apiExe -ArgumentList 'reset-admin-pwd', $AdminPwd -WorkingDirectory $apiDir -Wait -PassThru -NoNewWindow -RedirectStandardOutput $resetLog -RedirectStandardError (Join-Path $out 'reset-pwd-err.log')
Log ("reset-admin-pwd exit=" + $r.ExitCode + " out=" + ((Get-Content $resetLog -Raw -ErrorAction SilentlyContinue) -replace "`r?`n", ' '))
$api = Start-Process -FilePath $apiExe -WorkingDirectory $apiDir -RedirectStandardOutput (Join-Path $out 'api-out2.log') -RedirectStandardError (Join-Path $out 'api-err2.log') -PassThru
for ($i = 0; $i -lt 60; $i++) {
    Start-Sleep -Seconds 1
    try { Invoke-RestMethod -Uri "$ApiBase/api/version" -TimeoutSec 3 | Out-Null; break } catch { }
}

$login = PostJson '/api/admin/login' @{ username = 'admin'; password = $AdminPwd }
$token = $null
if ($login.data -is [string]) { $token = $login.data }
elseif ($login.data.token) { $token = $login.data.token }
if (-not $token) {
    # fall back to the random password printed on first init
    $m = Select-String -Path (Join-Path $out 'api-out.log') -Pattern 'Admin Password Is:\s*(\S+)' -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($m) {
        $pwd2 = $m.Matches[0].Groups[1].Value.Trim()
        Log ("fallback to first-init password from api log: " + $pwd2)
        $login = PostJson '/api/admin/login' @{ username = 'admin'; password = $pwd2 }
        if ($login.data -is [string]) { $token = $login.data } elseif ($login.data.token) { $token = $login.data.token }
    }
}
Check 'admin-login' ([bool]$token) ("code=" + $login.code)
if (-not $token) {
    Log ("login response: " + ($login | ConvertTo-Json -Depth 4 -Compress))
    $evidence | Set-Content (Join-Path $out 'strategy-report.txt')
    exit 1
}

# ---------- 3. hbbs / hbbr ----------
$hbRoot = Join-Path $out 'hb'
$hbbs = Join-Path $hbRoot 'hbbs.exe'
$hbbr = Join-Path $hbRoot 'hbbr.exe'
$p1 = Start-Process -FilePath $hbbs -ArgumentList '-r', '127.0.0.1', '-k', '_' -WorkingDirectory $hbRoot -RedirectStandardOutput (Join-Path $out 'hbbs.log') -RedirectStandardError (Join-Path $out 'hbbs-err.log') -PassThru
$p2 = Start-Process -FilePath $hbbr -ArgumentList '-k', '_' -WorkingDirectory $hbRoot -RedirectStandardOutput (Join-Path $out 'hbbr.log') -RedirectStandardError (Join-Path $out 'hbbr-err.log') -PassThru
Start-Sleep -Seconds 5
Check 'hbbs-running' (-not $p1.HasExited) ("pid=" + $p1.Id)
Check 'hbbr-running' (-not $p2.HasExited) ("pid=" + $p2.Id)
Check 'hbbs-21116-listening' ([bool](Get-NetTCPConnection -LocalPort 21116 -State Listen -ErrorAction SilentlyContinue)) 'tcp 21116'
Check 'hbbr-21117-listening' ([bool](Get-NetTCPConnection -LocalPort 21117 -State Listen -ErrorAction SilentlyContinue)) 'tcp 21117'

# ---------- 4. client config ----------
$cfgDir = Join-Path $env:APPDATA 'RustDesk\config'
New-Item -ItemType Directory -Force -Path $cfgDir | Out-Null
$cfg2 = Join-Path $cfgDir 'RustDesk2.toml'
$pubKey = ''
$pubFile = Join-Path $hbRoot 'id_ed25519.pub'
if (Test-Path $pubFile) { $pubKey = (Get-Content $pubFile -Raw).Trim() }
Log ("hbbs public key: [" + $pubKey + "]")
@"
[options]
custom-rendezvous-server = '127.0.0.1'
relay-server = '127.0.0.1'
api-server = '$ApiBase'
key = '$pubKey'
api-idle-heartbeat-interval-seconds = '15'
"@ | Set-Content -Path $cfg2 -Encoding utf8
Log ("client config: " + $cfg2)

$client = Start-Process -FilePath $instExe -ArgumentList '--server' -PassThru
Start-Sleep -Seconds 10
$procs = @(Get-CimInstance Win32_Process -Filter "Name='rustdesk.exe'" -ErrorAction SilentlyContinue)
Log ("client processes: " + (($procs | ForEach-Object { "$($_.ProcessId):$($_.CommandLine)" }) -join ' ; '))
Check 'client-running' ($procs.Count -ge 1) "$($procs.Count) process(es)"
Start-Sleep -Seconds 10
Log ("client config after start: " + ((Get-Content $cfg2) -join ' | '))
$actualId = (& $instExe --get-id 2>&1 | Out-String).Trim()
Log ("client actual id (--get-id): [" + $actualId + "]")
Check 'client-id-available' ($actualId -match '^\d{6,}$') $actualId
if ($actualId -match '^\d{6,}$') { $ClientId = $actualId }
$hbbsTail = (Get-Content (Join-Path $out 'hbbs.log') -Tail 60) -join "`n"
$registered = $hbbsTail -match 'update_pk'
Log ("hbbs registered client (update_pk): " + $registered)
Log ("hbbs log tail: " + ($hbbsTail -replace "`n", ' | '))

# ---------- 5. wait for the peer row created by /api/sysinfo ----------
$rowId = 0
for ($i = 0; $i -lt 40; $i++) {
    Start-Sleep -Seconds 3
    try {
        $list = GetJson '/api/admin/peer/list?page=1&page_size=100' $token
        $arr = @($list.data.list)
        $hit = $arr | Where-Object { $_.id -eq $ClientId } | Select-Object -First 1
        if ($hit) { $rowId = [int]$hit.row_id; break }
    } catch { Log ("peer list error: " + $_.Exception.Message) }
}
Check 'peer-registered-via-sysinfo' ($rowId -gt 0) ("id=$ClientId row_id=$rowId")

# ---------- 6. strategy v1: enable-file-transfer = N ----------
if ($rowId -gt 0) {
    $create = PostJson '/api/admin/strategy/create' @{ name = 'ci-v1'; config_options = @{ 'enable-file-transfer' = 'N' }; extra = @{} } $token
    $sid = [int]$create.data.id
    $v1 = [int64]$create.data.modified_at
    Check 'strategy-created' ($sid -gt 0) ("id=$sid modified_at=$v1")
    $assign = PostJson '/api/admin/strategy/assign' @{ strategy_id = $sid; peer_row_ids = @($rowId); device_group_ids = @() } $token
    Check 'strategy-assigned' ($assign.code -eq 0) ("code=" + $assign.code)

    $val = ''
    for ($i = 0; $i -lt 25; $i++) {
        Start-Sleep -Seconds 5
        $val = (& $instExe --option enable-file-transfer 2>&1 | Out-String).Trim()
        if ($val -eq 'N') { break }
    }
    Check 'option-applied-v1' ($val -eq 'N') ("--option enable-file-transfer => [$val]")

    # ---------- 7. strategy v2: same strategy, value flipped -> modified_at must change ----------
    $update = PostJson '/api/admin/strategy/update' @{ id = $sid; name = 'ci-v1'; config_options = @{ 'enable-file-transfer' = 'Y' }; extra = @{} } $token
    $v2 = [int64]$update.data.modified_at
    Check 'modified-at-changed' ($v2 -gt $v1) ("v1=$v1 v2=$v2")

    $val2 = ''
    for ($i = 0; $i -lt 25; $i++) {
        Start-Sleep -Seconds 5
        $val2 = (& $instExe --option enable-file-transfer 2>&1 | Out-String).Trim()
        if ($val2 -eq 'Y') { break }
    }
    Check 'option-reapplied-v2' ($val2 -eq 'Y') ("--option enable-file-transfer => [$val2]")

    # secondary evidence: client's own local timestamp equals server modified_at
    $localCfg = Join-Path $cfgDir 'RustDesk_local.toml'
    $stamp = ''
    if (Test-Path $localCfg) {
        $line = (Get-Content $localCfg | Where-Object { $_ -match 'strategy_timestamp' })
        Log ("RustDesk_local.toml: " + ($line -join ' | '))
        if ($line -match "'?(\d+)'?") { $stamp = $Matches[1] }
    }
    Check 'local-strategy-timestamp-matches' ($stamp -eq [string]$v2) ("local=$stamp server=$v2")
}

# ---------- 8. evidence dump ----------
foreach ($f in @('api-out.log', 'api-out2.log', 'hbbs.log')) {
    $p = Join-Path $out $f
    if (Test-Path $p) { Log ("---- " + $f + " (tail) ----"); Log ((Get-Content $p -Tail 15) -join "`n") }
}
foreach ($d in @((Join-Path $env:PROGRAMDATA 'RustDesk\log'), (Join-Path $env:APPDATA 'RustDesk\log'))) {
    if (Test-Path $d) {
        Log ("---- client log dir " + $d + " ----")
        Get-ChildItem $d -Filter *.log | Sort-Object LastWriteTime -Descending | Select-Object -First 1 | ForEach-Object {
            Log ((Select-String -Path $_.FullName -Pattern 'strategy|Heartbeat failed|hbbs' -SimpleMatch:$false -ErrorAction SilentlyContinue | Select-Object -Last 15 | ForEach-Object { $_.Line }) -join "`n")
        }
    }
}
Log ("---- final client config ----")
Log ((Get-Content $cfg2) -join "`n")
$localCfg = Join-Path $cfgDir 'RustDesk_local.toml'
if (Test-Path $localCfg) { Log ((Get-Content $localCfg) -join "`n") } else { Log 'RustDesk_local.toml missing' }

# ---------- 9. cleanup ----------
Get-Process -Name rustdesk -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
foreach ($p in @($api, $p1, $p2)) { if ($p -and -not $p.HasExited) { $p.Kill() } }

$evidence | Set-Content (Join-Path $out 'strategy-report.txt')
Log ("===== SUMMARY =====")
if ($fails.Count -eq 0) { Log 'ALL STRATEGY CHECKS PASSED'; exit 0 }
Log ("FAILED: " + ($fails -join ', ')); exit 1
