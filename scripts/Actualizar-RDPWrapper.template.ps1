# Compatible with Windows PowerShell 5.1. No downloads or DLL modifications.
# Generated from this fork. See package.json for configuration source and test status.
[CmdletBinding()]
param([ValidateSet('Prepare','Apply','Recover')][string]$Mode = 'Prepare')

$ErrorActionPreference = 'Stop'
$script:ExpectedVersion = '__TERMSRV_VERSION__'
$script:ExpectedHash = '__INI_SHA256__'
$script:ExpectedDllHash = '__TERMSRV_SHA256__'
$script:ApplyTask = 'RDPWrapper-INI-Apply'
$script:RecoverTask = 'RDPWrapper-INI-Recover'
$script:RunDir = $PSScriptRoot
$script:ThisScript = $PSCommandPath

function Write-Log([string]$Message) {
    $line = '{0:yyyy-MM-dd HH:mm:ss} {1}' -f (Get-Date), $Message
    try { Add-Content -LiteralPath (Join-Path $script:RunDir 'resultado.log') -Value $line -Encoding UTF8 }
    catch { [Console]::Error.WriteLine($line) }
}

function Assert-Hash([string]$Path, [string]$Expected) {
    if ((Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash -ne $Expected) {
        throw "El archivo no coincide con la copia validada: $Path"
    }
}

function Get-PeMachine([string]$Path) {
    $reader = New-Object IO.BinaryReader([IO.File]::OpenRead($Path))
    try {
        if ($reader.BaseStream.Length -lt 64 -or $reader.ReadUInt16() -ne 0x5A4D) { throw 'Cabecera MZ invalida.' }
        $reader.BaseStream.Position = 0x3C
        $peOffset = $reader.ReadUInt32()
        if ($peOffset -gt ($reader.BaseStream.Length - 6)) { throw 'Cabecera PE fuera del archivo.' }
        $reader.BaseStream.Position = $peOffset
        if ($reader.ReadUInt32() -ne 0x00004550) { throw 'Firma PE invalida.' }
        return $reader.ReadUInt16()
    } finally { $reader.Dispose() }
}

function Assert-Platform {
    if (-not [Environment]::Is64BitOperatingSystem -or -not [Environment]::Is64BitProcess) {
        throw 'Se necesita Windows y PowerShell de 64 bits. Usa EJECUTAR-COMO-ADMIN.cmd.'
    }
    $dllPath = "$env:SystemRoot\System32\termsrv.dll"
    if ((Get-PeMachine -Path $dllPath) -ne 0x8664) { throw 'La DLL no es AMD64/x64. No se modificara el servicio.' }
    if ($script:ExpectedDllHash) { Assert-Hash -Path $dllPath -Expected $script:ExpectedDllHash }
    $v = (Get-Item -LiteralPath $dllPath).VersionInfo
    $version = '{0}.{1}.{2}.{3}' -f $v.FileMajorPart,$v.FileMinorPart,$v.FileBuildPart,$v.FilePrivatePart
    if ($version -ne $script:ExpectedVersion) {
        throw "DLL detectada: $version. Este paquete es solo para $script:ExpectedVersion x64."
    }
}

function Get-TargetIni {
    $key = 'HKLM:\SYSTEM\CurrentControlSet\Services\TermService\Parameters'
    $dll = [Environment]::ExpandEnvironmentVariables((Get-ItemProperty -LiteralPath $key -Name ServiceDll).ServiceDll).Trim('"')
    if ([IO.Path]::GetFileName($dll) -ine 'rdpwrap.dll' -or -not (Test-Path -LiteralPath $dll -PathType Leaf)) {
        throw 'TermService no apunta a un rdpwrap.dll instalado. No se modificara el servicio.'
    }
    $target = Join-Path (Split-Path -Parent $dll) 'rdpwrap.ini'
    if (-not (Test-Path -LiteralPath $target -PathType Leaf)) { throw "No existe $target" }
    return $target
}

function Get-RunningDependents([string]$Name = 'TermService') {
    foreach ($dependent in (Get-Service -Name $Name).DependentServices) {
        if ($dependent.Status -ne 'Stopped') {
            Get-RunningDependents -Name $dependent.Name
            $dependent.Name
        }
    }
}

function Stop-RdpServices {
    # Children first. ServiceController.Stop does not kill the shared svchost.
    $names = @(@(Get-RunningDependents | Select-Object -Unique) + 'TermService')
    foreach ($name in $names) {
        $service = Get-Service -Name $name
        $service.Refresh()
        if ($service.Status -ne 'Stopped') {
            Write-Log "Deteniendo $name"
            if ($service.Status -ne 'StopPending') { $service.Stop() }
            $service.WaitForStatus([ServiceProcess.ServiceControllerStatus]::Stopped, [TimeSpan]::FromSeconds(30))
        }
    }
}

function Start-RdpServices($State) {
    $service = Get-Service -Name TermService
    $service.Refresh()
    if ($service.Status -eq 'StopPending') {
        $service.WaitForStatus([ServiceProcess.ServiceControllerStatus]::Stopped, [TimeSpan]::FromSeconds(30))
        $service.Refresh()
    }
    if ($service.Status -eq 'Stopped') { $service.Start() }
    $service.WaitForStatus([ServiceProcess.ServiceControllerStatus]::Running, [TimeSpan]::FromSeconds(30))
    Write-Log 'TermService: Running'
    $names = @($State.Dependents)
    [Array]::Reverse($names)
    foreach ($name in $names) {
        try {
            $dependent = Get-Service -Name $name
            if ($dependent.Status -eq 'Stopped') { $dependent.Start() }
            $dependent.WaitForStatus([ServiceProcess.ServiceControllerStatus]::Running, [TimeSpan]::FromSeconds(15))
        } catch { Write-Log "Aviso al restaurar dependiente ${name}: $($_.Exception.Message)" }
    }
}

function Wait-RdpListener([int]$Port) {
    $deadline = (Get-Date).AddSeconds(30)
    $stableChecks = 0
    do {
        $service = Get-CimInstance -ClassName Win32_Service -Filter "Name='TermService'"
        $listeners = @(Get-NetTCPConnection -State Listen -LocalPort $Port -ErrorAction SilentlyContinue)
        $listening = @($listeners | Where-Object { $_.OwningProcess -eq $service.ProcessId }).Count -gt 0
        if ($service.State -eq 'Running' -and $listening) { $stableChecks++ } else { $stableChecks = 0 }
        if ($stableChecks -ge 10) { Write-Log "Puerto RDP $Port escuchando durante 10 comprobaciones."; return }
        Start-Sleep -Seconds 1
    } while ((Get-Date) -lt $deadline)
    throw "TermService no mantuvo el puerto RDP $Port escuchando."
}

function Save-State($State) {
    $State | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $script:RunDir 'state.json') -Encoding UTF8
}

function Write-Result([string]$Status) {
    # Atomic completion marker: recovery never accepts a partially written marker.
    $temp = Join-Path $script:RunDir 'completado.tmp'
    @{ Status = $Status; Time = (Get-Date).ToString('o') } | ConvertTo-Json | Set-Content -LiteralPath $temp -Encoding UTF8
    $destination = Join-Path $script:RunDir 'completado.json'
    if (Test-Path -LiteralPath $destination) { [IO.File]::Replace($temp, $destination, (Join-Path $script:RunDir 'completado-anterior.json')) }
    else { [IO.File]::Move($temp, $destination) }
    Write-Log "RESULTADO: $Status"
}

function Restore-Original($State) {
    Write-Log 'Restaurando INI original.'
    try {
        Assert-Hash -Path $State.Backup -Expected $State.BackupHash
        Stop-RdpServices
        Copy-Item -LiteralPath $State.Backup -Destination $State.Target -Force
        Assert-Hash -Path $State.Target -Expected $State.BackupHash
    } finally {
        # Even if stop/copy fails, always attempt to bring TermService back.
        Start-RdpServices -State $State
    }
    Wait-RdpListener -Port $State.Port
    Write-Result 'RESTAURADO: se recupero el INI anterior'
}

function Invoke-Apply($State) {
    $started = Join-Path $script:RunDir 'cambio-iniciado.txt'
    if (Test-Path -LiteralPath (Join-Path $script:RunDir 'completado.json')) { return }
    try {
        Assert-Platform
        if ((Get-TargetIni) -ine $State.Target) { throw 'Cambio la ruta instalada de RDP Wrapper.' }
        Assert-Hash -Path $State.Source -Expected $script:ExpectedHash
        Assert-Hash -Path $State.Backup -Expected $State.BackupHash
        Assert-Hash -Path $State.Target -Expected $State.BackupHash
        # Refresh dependency state immediately before the stop; persist before touching services.
        $State.Dependents = @(Get-RunningDependents | Select-Object -Unique)
        Save-State $State
        Set-Content -LiteralPath $started -Value 'Cambio iniciado' -Encoding ASCII
        Write-Log 'Inicio del cambio automatico.'
        Stop-RdpServices
        Copy-Item -LiteralPath $State.Source -Destination $State.Target -Force
        Assert-Hash -Path $State.Target -Expected $script:ExpectedHash
        Start-RdpServices -State $State
        Wait-RdpListener -Port $State.Port
        Write-Result 'ACTUALIZADO: servicio y puerto disponibles; falta comprobar un inicio de sesion RDP'
    } catch {
        Write-Log "ERROR: $($_.Exception.Message)"
        if (Test-Path -LiteralPath $started) {
            try { Restore-Original -State $State }
            catch { Write-Log "ERROR DE RESTAURACION: $($_.Exception.Message)" }
        } else {
            Write-Result 'CANCELADO: validacion fallida antes de modificar el servicio'
        }
        throw
    }
}

function Remove-OurTasks {
    foreach ($name in @($script:ApplyTask, $script:RecoverTask)) {
        Unregister-ScheduledTask -TaskName $name -Confirm:$false -ErrorAction SilentlyContinue
    }
}

function Invoke-Recovery($State) {
    Write-Log 'Comprobacion de recuperacion a los 5 minutos.'
    # Prevent a late-starting worker from racing with recovery.
    Disable-ScheduledTask -TaskName $script:ApplyTask -ErrorAction SilentlyContinue | Out-Null
    Stop-ScheduledTask -TaskName $script:ApplyTask -ErrorAction SilentlyContinue
    $deadline = (Get-Date).AddSeconds(20)
    do {
        $task = Get-ScheduledTask -TaskName $script:ApplyTask -ErrorAction SilentlyContinue
        if ($null -eq $task -or $task.State -ne 'Running') { break }
        Start-Sleep -Seconds 1
    } while ((Get-Date) -lt $deadline)
    if ($null -ne $task -and $task.State -eq 'Running') { throw 'La tarea principal no se detuvo; se evita un cambio simultaneo.' }
    $completion = Join-Path $script:RunDir 'completado.json'
    if (Test-Path -LiteralPath $completion) {
        $result = Get-Content -Raw -LiteralPath $completion | ConvertFrom-Json
        if ($result.Status -like 'ACTUALIZADO:*') {
            try {
                Wait-RdpListener -Port $State.Port
                Write-Log 'Actualizacion finalizada; el servicio sigue escuchando.'
                Remove-OurTasks
                return
            } catch { Write-Log "Fallo despues de actualizar: $($_.Exception.Message). Se restaurara el respaldo." }
        } else {
            Write-Log 'El intento ya fue cancelado o restaurado. No se cambia el INI.'
            Remove-OurTasks
            return
        }
    }
    if (-not (Test-Path -LiteralPath (Join-Path $script:RunDir 'cambio-iniciado.txt'))) {
        Write-Result 'CANCELADO: la tarea principal no llego a modificar el servicio'
        Remove-OurTasks
        return
    }
    Restore-Original -State $State
    Remove-OurTasks
}

function Invoke-PrepareCore {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'Haz clic derecho en EJECUTAR-COMO-ADMIN.cmd y elige Ejecutar como administrador.'
    }
    Assert-Platform
    Import-Module ScheduledTasks
    foreach ($name in @($script:ApplyTask, $script:RecoverTask)) {
        if (Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue) {
            throw "Ya existe $name. Espera a que termine; consulta los registros antes de volver a ejecutar."
        }
    }
    $source = Join-Path $PSScriptRoot 'rdpwrap.ini'
    Assert-Hash -Path $source -Expected $script:ExpectedHash
    $target = Get-TargetIni
    if ((Get-Service TermService).StartType -eq 'Disabled') { throw 'TermService esta deshabilitado. No se hara el cambio.' }
    $port = [int](Get-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server\WinStations\RDP-Tcp' -Name PortNumber).PortNumber
    $runId = (Get-Date -Format 'yyyyMMdd-HHmmss') + '-' + [Guid]::NewGuid().ToString('N').Substring(0,8)
    $script:RunDir = Join-Path $env:ProgramData ("RDPWrapper-AutoFix-" + $runId)
    $acl = New-Object Security.AccessControl.DirectorySecurity
    $acl.SetAccessRuleProtection($true, $false)
    foreach ($sid in @('S-1-5-18','S-1-5-32-544')) {
        $account = New-Object Security.Principal.SecurityIdentifier($sid)
        $rule = New-Object Security.AccessControl.FileSystemAccessRule($account,'FullControl','ContainerInherit,ObjectInherit','None','Allow')
        $acl.AddAccessRule($rule)
    }
    # Windows PowerShell / .NET Framework supports creating with a protected ACL.
    [IO.Directory]::CreateDirectory($script:RunDir, $acl) | Out-Null
    $worker = Join-Path $script:RunDir 'Actualizar-RDPWrapper.ps1'
    Copy-Item -LiteralPath $script:ThisScript -Destination $worker
    $staged = Join-Path $script:RunDir 'rdpwrap.nuevo.ini'
    $backup = Join-Path $script:RunDir 'rdpwrap.original.ini'
    Copy-Item -LiteralPath $source -Destination $staged
    Copy-Item -LiteralPath $target -Destination $backup
    Assert-Hash -Path $staged -Expected $script:ExpectedHash
    $state = [pscustomobject]@{
        Target = $target; Source = $staged; Backup = $backup
        BackupHash = (Get-FileHash -LiteralPath $backup -Algorithm SHA256).Hash
        Port = $port; Dependents = @(Get-RunningDependents | Select-Object -Unique)
    }
    Assert-Hash -Path $target -Expected $state.BackupHash
    Save-State $state
    Write-Log "Validado $script:ExpectedVersion x64. Destino: $target. Respaldo: $backup"
    $account = New-ScheduledTaskPrincipal -UserId 'S-1-5-18' -LogonType ServiceAccount -RunLevel Highest
    $settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 3)
    $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $applyAction = New-ScheduledTaskAction -Execute $ps -Argument ('-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File "{0}" -Mode Apply' -f $worker) -WorkingDirectory $script:RunDir
    $recoverAction = New-ScheduledTaskAction -Execute $ps -Argument ('-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File "{0}" -Mode Recover' -f $worker) -WorkingDirectory $script:RunDir
    # Recovery MUST be registered before the main task is allowed to start.
    try {
        Register-ScheduledTask -TaskName $script:RecoverTask -Action $recoverAction -Principal $account -Settings $settings -Trigger (New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(5)) -Description 'Restaura el INI anterior si se interrumpe la actualizacion RDP Wrapper.' | Out-Null
        Register-ScheduledTask -TaskName $script:ApplyTask -Action $applyAction -Principal $account -Settings $settings -Trigger (New-ScheduledTaskTrigger -Once -At (Get-Date).AddSeconds(30)) -Description 'Actualiza el INI de RDP Wrapper fuera de la sesion RDP.' | Out-Null
        $registered = Get-ScheduledTask -TaskName $script:ApplyTask
        if ($registered.State -eq 'Disabled') { throw 'La tarea principal quedo deshabilitada.' }
    } catch {
        Remove-OurTasks
        throw
    }
    Write-Host ''
    Write-Host 'LISTO. El cambio comenzara en unos 30 segundos como SYSTEM.' -ForegroundColor Green
    Write-Host 'Tu conexion RDP se cortara temporalmente. Intenta reconectar despues de 1-2 minutos.'
    Write-Host 'Si hay un error, se intentara restaurar el INI anterior. Recuperacion adicional a los 5 minutos.'
    Write-Host "Registro y copia de seguridad: $script:RunDir"
    Write-Host 'El paquete contiene offsets comunitarios: servicio/puerto disponibles no garantizan un inicio de sesion.'
}

function Invoke-Prepare {
    # Serialize setup so two launchers cannot remove each other's recovery tasks.
    $mutex = New-Object Threading.Mutex($false, 'Global\RDPWrapper-Ini-Prepare')
    $held = $false
    try {
        try { $held = $mutex.WaitOne(0) }
        catch [Threading.AbandonedMutexException] { $held = $true }
        if (-not $held) { throw 'Otra preparacion de RDP Wrapper esta en curso. Espera a que termine.' }
        Invoke-PrepareCore
    } finally {
        if ($held) { $mutex.ReleaseMutex() }
        $mutex.Dispose()
    }
}

# Dot-sourcing loads functions only, so verification can use simulated services/tasks.
if ($MyInvocation.InvocationName -ne '.') {
    try {
        switch ($Mode) {
            'Prepare' { Invoke-Prepare }
            'Apply' { Invoke-Apply (Get-Content -Raw -LiteralPath (Join-Path $script:RunDir 'state.json') | ConvertFrom-Json) }
            'Recover' { Invoke-Recovery (Get-Content -Raw -LiteralPath (Join-Path $script:RunDir 'state.json') | ConvertFrom-Json) }
        }
    } catch {
        try { Write-Log "FALLO FINAL (${Mode}): $($_.Exception.Message)" } catch { }
        Write-Error $_
        exit 1
    }
}
