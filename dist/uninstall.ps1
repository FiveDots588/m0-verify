#Requires -RunAsAdministrator
$ErrorActionPreference = 'Continue'
$App = 'RustAgent'

& sc.exe stop $App | Out-Null
Start-Sleep -Seconds 3
& sc.exe delete $App | Out-Null
Get-Process -Name $App -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue

Remove-Item "C:\Program Files\$App" -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item "$env:APPDATA\$App" -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item "$env:PROGRAMDATA\$App" -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item "$env:SystemRoot\System32\config\systemprofile\AppData\Roaming\$App" -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item "HKLM:\SOFTWARE\$App" -Recurse -Force -ErrorAction SilentlyContinue

Write-Host "$App removed."
