$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$temp = Join-Path ([IO.Path]::GetTempPath()) ('rdp-maint-test-' + [Guid]::NewGuid().ToString('N'))
[IO.Directory]::CreateDirectory($temp) | Out-Null
. (Join-Path $root 'scripts\Invoke-Maintenance.ps1') -ConfigPath (Join-Path $temp 'config.json')
$script:Architecture = 'x64'
$script:ApplyCalls = 0
$script:FailUpdate = $false
$script:ListenerHealthy = $true
$script:TermsrvVersion = '10.0.19041.7940'
$script:InstalledDll = Join-Path $temp 'rdpwrap.dll'
function Get-RdpDetectedSystem { [pscustomobject]@{WindowsBuild='19045';WindowsUBR=7940;TermsrvVersion=$script:TermsrvVersion;Architecture=$script:Architecture} }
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

$script:Architecture = 'x64'
$script:ListenerHealthy = $true
$script:FailUpdate = $false
$script:TermsrvVersion = '10.0.20348.6016'
$lf6016 = [Text.Encoding]::UTF8.GetBytes("[10.0.20348.6016]`nSingleUserPatch.x64=1`n")
$crlf6016 = ConvertTo-RdpLegacyIniBytes $lf6016
$mixed6016 = [Text.Encoding]::UTF8.GetBytes("[10.0.20348.6016]`r`nSingleUserPatch.x64=1`n")
$bom6016 = [byte[]]([byte[]](0xEF,0xBB,0xBF) + $crlf6016)
foreach ($case in @(
    @{Name='LF';Bytes=$lf6016;LogPattern='LF_sueltos=2'},
    @{Name='mixed';Bytes=$mixed6016;LogPattern='CRLF=1; LF_sueltos=1'},
    @{Name='BOM';Bytes=$bom6016;LogPattern='BOM=True'}
)) {
    [IO.File]::WriteAllBytes($installedIni,$case.Bytes)
    $before = $script:ApplyCalls
    Invoke-RdpMaintenance $config
    if ($script:ApplyCalls -ne ($before + 1)) { throw "$($case.Name) format with exact .6016 and healthy listener must invoke updater once" }
    if ([Convert]::ToBase64String([IO.File]::ReadAllBytes($installedIni)) -ne [Convert]::ToBase64String($case.Bytes)) { throw 'Maintenance must delegate installation to the updater, not write the installed INI directly' }
    if ((Get-Content -LiteralPath $script:RdpMaintenanceLog -Raw) -notmatch [regex]::Escape($case.LogPattern)) { throw "$($case.Name) format repair reason was not logged" }
    # Simulate the safe updater having installed canonical bytes, then run maintenance again.
    [IO.File]::WriteAllBytes($installedIni,$crlf6016)
    Invoke-RdpMaintenance $config
    if ($script:ApplyCalls -ne ($before + 1)) { throw "$($case.Name) repair must not trigger another application after CRLF is installed" }
    Write-Output "PASS: .6016 exact/healthy $($case.Name) triggers one update; canonical CRLF skips the next run."
}
