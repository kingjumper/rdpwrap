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
    $bytes = [IO.File]::ReadAllBytes($iniPath)
    try { $legacyBytes = ConvertTo-RdpLegacyIniBytes $bytes }
    catch {
        Write-MaintenanceLog 'El INI instalado no contiene UTF-8 valido. Se solicita reparacion segura del formato.'
        return $false
    }
    $canonical = ($bytes.Length -eq $legacyBytes.Length)
    if ($canonical) {
        for ($i=0; $i -lt $bytes.Length; $i++) {
            if ($bytes[$i] -ne $legacyBytes[$i]) { $canonical = $false; break }
        }
    }
    $text = [Text.Encoding]::UTF8.GetString($bytes)
    if (-not $canonical) {
        $hasBom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
        $crlfCount = [regex]::Matches($text,"`r`n").Count
        $bareLfCount = [regex]::Matches($text,"(?<!`r)`n").Count
        $bareCrCount = [regex]::Matches($text,"`r(?!`n)").Count
        Write-MaintenanceLog "INI incompatible con wrapper heredado: BOM=$hasBom; CRLF=$crlfCount; LF_sueltos=$bareLfCount; CR_sueltos=$bareCrCount. Se solicita reparacion segura del formato."
        return $false
    }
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
        Write-MaintenanceLog 'Existe entrada exacta, el INI usa UTF-8 sin BOM y CRLF, y el servicio escucha. No se reinicia ni cambia el INI.'
        return
    }
    Write-MaintenanceLog 'Falta soporte exacto, formato compatible o disponibilidad basica. Se consulta el catalogo; si falta la version se intentara generar un candidato.'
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
