# Installed as a SYSTEM startup task only by Enable-AutoMaintenance.ps1.
param([Parameter(Mandatory=$true)][string]$ConfigPath)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Update-RDPWrapper.ps1')
$script:RdpMaintenanceLog = Join-Path (Split-Path -Parent $ConfigPath) 'mantenimiento.log'
function Write-MaintenanceLog([string]$Message) {
    try { Add-Content -LiteralPath $script:RdpMaintenanceLog -Encoding UTF8 -Value ('{0:o} {1}' -f (Get-Date),$Message) }
    catch { [Console]::Error.WriteLine($Message) }
}
function Test-InstalledRdpConfiguration($Detection) {
    $dll = [Environment]::ExpandEnvironmentVariables((Get-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Services\TermService\Parameters' -Name ServiceDll).ServiceDll).Trim('"')
    if ([IO.Path]::GetFileName($dll) -ine 'rdpwrap.dll') { throw 'RDP Wrapper no esta instalado. No se modifica TermService.' }
    $iniPath = Join-Path (Split-Path -Parent $dll) 'rdpwrap.ini'
    $text = [IO.File]::ReadAllText($iniPath)
    $pattern = '(?ms)^\[' + [regex]::Escape($Detection.TermsrvVersion) + '\]\s*\r?\n(.*?)(?=^\[|\z)'
    $matches = [regex]::Matches($text,$pattern)
    if ($matches.Count -ne 1 -or $matches[0].Groups[1].Value -notmatch '(?m)^\s*\w+\.x64\s*=') { return $false }
    $service = Get-CimInstance -ClassName Win32_Service -Filter "Name='TermService'"
    $port = (Get-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server\WinStations\RDP-Tcp' -Name PortNumber).PortNumber
    $listeners = @(Get-NetTCPConnection -State Listen -LocalPort $port -ErrorAction SilentlyContinue)
    return ($service.State -eq 'Running' -and @($listeners | Where-Object { $_.OwningProcess -eq $service.ProcessId }).Count -gt 0)
}
function Invoke-RdpMaintenance($Config) {
    $detected = Get-RdpDetectedSystem
    Write-MaintenanceLog "Windows $($detected.WindowsBuild).$($detected.WindowsUBR); DLL $($detected.TermsrvVersion) $($detected.Architecture)"
    if ($detected.Architecture -ne 'x64') { throw 'El mantenimiento automatico solo admite DLL x64.' }
    if (Test-InstalledRdpConfiguration $detected) {
        Write-MaintenanceLog 'Existe entrada exacta y el servicio escucha. No se reinicia ni cambia el INI.'
        return
    }
    Write-MaintenanceLog 'Falta soporte exacto o disponibilidad basica. Se consulta el catalogo; si falta la version se intentara generar un candidato.'
    Invoke-RdpAutoUpdate -DoApply -DoGenerateMissing -Repo $Config.repository -Ref $Config.branch | Out-String | ForEach-Object { Write-MaintenanceLog $_ }
}
if ($MyInvocation.InvocationName -ne '.') {
    try {
        $config = Get-Content -Raw -LiteralPath $ConfigPath | ConvertFrom-Json
        Invoke-RdpMaintenance $config
    } catch {
        Write-MaintenanceLog "ERROR: $($_.Exception.Message)"
        Write-Error $_
        exit 1
    }
}
