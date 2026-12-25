#Requires -RunAsAdministrator
param(
    [Parameter(Mandatory = $true)][string]$Server,
    [Parameter(Mandatory = $true)][string]$Key,
    [Parameter(Mandatory = $true)][string]$Password,
    [string]$ApiServer = '',
    [string]$Relay = ''
)

$ErrorActionPreference = 'Stop'
$App = 'RustAgent'
$Dir = Split-Path -Parent $MyInvocation.MyCommand.Path
$Dst = "C:\Program Files\$App"
$Exe = "$Dst\$App.exe"
if (-not $ApiServer) { $ApiServer = "http://${Server}:21114" }
if (-not $Relay) { $Relay = $Server }

foreach ($f in @("$Dir\$App.exe", "$Dir\custom.txt")) {
    if (-not (Test-Path $f)) { throw "missing $f" }
}

function WriteText([string]$Path, [string]$Value) {
    [System.IO.File]::WriteAllText($Path, $Value, (New-Object System.Text.UTF8Encoding($false)))
}

if (Get-Service -Name $App -ErrorAction SilentlyContinue) {
    & sc.exe stop $App | Out-Null
    Start-Sleep -Seconds 5
    & sc.exe delete $App | Out-Null
    Start-Sleep -Seconds 2
}
Get-Process -Name $App -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue

New-Item -ItemType Directory -Force $Dst | Out-Null
Copy-Item "$Dir\$App.exe" $Exe -Force
Copy-Item "$Dir\custom.txt" "$Dst\custom.txt" -Force

# is_installed() 先读这个键；缺它时按 C:\Program Files\<App>\<App>.exe 回落，但机器上装过官方
# RustDesk 的话可能被 Uninstall/IS1 键带偏，所以显式写我们自己的 InstallState（不写卸载列表条目）。
New-Item -Path "HKLM:\SOFTWARE\$App\InstallState\$App" -Force | Out-Null
Set-ItemProperty -Path "HKLM:\SOFTWARE\$App\InstallState\$App" -Name 'InstallLocation' -Value "$Dst\"

$cfg = @"
[options]
custom-rendezvous-server = '$Server'
relay-server = '$Relay'
api-server = '$ApiServer'
key = '$Key'
api-idle-heartbeat-interval-seconds = '15'
"@
foreach ($root in @($env:APPDATA, "$env:SystemRoot\System32\config\systemprofile\AppData\Roaming")) {
    $confDir = Join-Path $root "$App\config"
    New-Item -ItemType Directory -Force $confDir | Out-Null
    WriteText (Join-Path $confDir "${App}2.toml") $cfg
}

Write-Host "== version =="
& $Exe --version

Write-Host "== service =="
$binPath = '"' + $Exe + '" --service'
& sc.exe create $App binPath= $binPath start= auto DisplayName= "$App Agent" | Out-Null
& sc.exe description $App "$App headless agent" | Out-Null
& sc.exe start $App | Out-Null
Start-Sleep -Seconds 20
& sc.exe query $App

# --password 经 IPC 让运行中的服务写配置；服务没起来时会静默失败且退出码仍是 0，必须看输出
$pwOut = (& $Exe --password $Password 2>&1 | Out-String).Trim()
Write-Host "password: $pwOut"
if ($pwOut -notmatch 'Done') { throw "password not applied, is the service running? output: $pwOut" }

$id = (& $Exe --get-id 2>&1 | Out-String).Trim()
Write-Host ''
Write-Host "installed. ID = $id"
