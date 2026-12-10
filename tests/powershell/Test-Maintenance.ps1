$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$temp = Join-Path ([IO.Path]::GetTempPath()) ('rdp-maint-test-' + [Guid]::NewGuid().ToString('N'))
[IO.Directory]::CreateDirectory($temp) | Out-Null
. (Join-Path $root 'scripts\Invoke-Maintenance.ps1') -ConfigPath (Join-Path $temp 'config.json')
$script:Architecture = 'x64'
$script:ApplyCalls = 0
$script:FailUpdate = $false
$script:ListenerHealthy = $true
$script:InstalledDll = Join-Path $temp 'rdpwrap.dll'
function Get-RdpDetectedSystem { [pscustomobject]@{WindowsBuild='19045';WindowsUBR=7940;TermsrvVersion='10.0.19041.7940';Architecture=$script:Architecture} }
function Get-ItemProperty { param($LiteralPath,$Name) if ($Name -eq 'ServiceDll') { [pscustomobject]@{ServiceDll=$script:InstalledDll} } else { [pscustomobject]@{PortNumber=3395} } }
function Get-CimInstance { param($ClassName,$Filter) [pscustomobject]@{State='Running';ProcessId=777} }
function Get-NetTCPConnection { param($State,$LocalPort,$ErrorAction) if ($LocalPort -ne 3395) { throw 'Wrong RDP port' }; if ($script:ListenerHealthy) { [pscustomobject]@{OwningProcess=777} } }
function Invoke-RdpAutoUpdate {
    param([switch]$DoApply,[switch]$DoGenerateMissing,$Repo,$Ref)
    if (-not $DoApply -or -not $DoGenerateMissing -or $Repo -ne 'kingjumper/rdpwrap' -or $Ref -ne 'MOD') { throw 'Incorrect maintenance updater arguments' }
    $script:ApplyCalls++
    if ($script:FailUpdate) { throw 'Simulated symbol/network failure' }
}
$config = [pscustomobject]@{repository='kingjumper/rdpwrap';branch='MOD'}
$installedIni = Join-Path $temp 'rdpwrap.ini'
[IO.File]::WriteAllText($installedIni,"[10.0.19041.7940]`r`nSingleUserPatch.x64=1`r`n")
Invoke-RdpMaintenance $config
if ($script:ApplyCalls -ne 0) { throw 'Healthy exact configuration must not restart' }
Write-Output 'PASS: Healthy exact configuration skips all updates.'
[IO.File]::WriteAllText($installedIni,"[10.0.19041.7811]`r`nSingleUserPatch.x64=1`r`n")
Invoke-RdpMaintenance $config
if ($script:ApplyCalls -ne 1) { throw 'Missing version must invoke automatic candidate pipeline' }
Write-Output 'PASS: New DLL version invokes selection/generation pipeline.'
[IO.File]::WriteAllText($installedIni,"[10.0.19041.7940]`r`nSingleUserPatch.x64=1`r`n")
$script:ListenerHealthy = $false
Invoke-RdpMaintenance $config
if ($script:ApplyCalls -ne 2) { throw 'Unavailable listener must request repair' }
Write-Output 'PASS: Unavailable listener requests repair.'
$script:FailUpdate = $true
try { Invoke-RdpMaintenance $config; throw 'Expected failure missing' } catch { if ($_.Exception.Message -ne 'Simulated symbol/network failure') { throw } }
Write-Output 'PASS: Failed generation propagates without direct service changes.'
$script:Architecture = 'ARM64'
try { Invoke-RdpMaintenance $config; throw 'Expected architecture rejection' } catch { if ($_.Exception.Message -eq 'Expected architecture rejection') { throw } }
if ($script:ApplyCalls -ne 3) { throw 'Unsupported architecture must not call updater' }
Write-Output 'PASS: Unsupported architecture is rejected before updater.'
