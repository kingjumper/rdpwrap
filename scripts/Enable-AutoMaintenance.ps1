# Opt-in installer. Merely downloading this repository does not enable maintenance.
[CmdletBinding()]
param(
    [ValidatePattern('^[A-Za-z0-9][A-Za-z0-9-]{0,38}/[A-Za-z0-9][A-Za-z0-9._-]{0,99}$')][string]$Repository='kingjumper/rdpwrap',
    [ValidateNotNullOrEmpty()][string]$Branch='MOD',
    [switch]$RunNow
)
$ErrorActionPreference = 'Stop'
function Install-RdpAutoMaintenance {
    $principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator) -or -not [Environment]::Is64BitProcess) {
        throw 'Usa Windows PowerShell de 64 bits como administrador.'
    }
    $taskName = 'RDPWrapper-AutoMaintenance'
    if (Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue) { throw 'Ya existe RDPWrapper-AutoMaintenance. Conserva su instalacion; desactiva/elimina esa tarea antes de instalar otra version.' }
    $generator = Join-Path (Split-Path -Parent $PSScriptRoot) 'generator'
    if (-not (Test-Path -LiteralPath (Join-Path $generator 'manifest.json'))) { throw 'Falta generator/manifest.json. Usa el artefacto completo de compilacion con generacion por simbolos.' }
    $required = @('Update-RDPWrapper.ps1','Generate-Candidate.ps1','Actualizar-RDPWrapper.template.ps1','Invoke-Maintenance.ps1')
    foreach ($name in $required) { if (-not (Test-Path -LiteralPath (Join-Path $PSScriptRoot $name))) { throw "Falta $name" } }
    # Validate bundled executable/dependency hashes without executing them.
    $manifest = Get-Content -Raw -LiteralPath (Join-Path $generator 'manifest.json') | ConvertFrom-Json
    if ($manifest.schema_version -ne 1 -or $manifest.mode -ne 'symbols-only') { throw 'Manifiesto de generador invalido.' }
    $requiredNames = @('RDPWrapOffsetFinder.exe','dbghelp.dll','symsrv.dll','symsrv.yes')
    $actualNames = @($manifest.files | ForEach-Object { $_.name })
    if ($actualNames.Count -ne 4 -or @(Compare-Object ($requiredNames | Sort-Object) ($actualNames | Sort-Object)).Count) { throw 'El manifiesto no incluye exactamente las dependencias requeridas.' }
    foreach ($file in $manifest.files) {
        if ($file.name -notmatch '^[A-Za-z0-9_.-]+$' -or $file.sha256 -notmatch '^[A-Fa-f0-9]{64}$') { throw 'Entrada de manifiesto invalida.' }
        if ((Get-FileHash -LiteralPath (Join-Path $generator $file.name) -Algorithm SHA256).Hash -ne $file.sha256) { throw "Hash incorrecto: $($file.name)" }
    }
    $folder = Join-Path $env:ProgramData ('RDPWrapper-Maintenance-' + [Guid]::NewGuid().ToString('N'))
    $acl = New-Object Security.AccessControl.DirectorySecurity
    $acl.SetAccessRuleProtection($true,$false)
    foreach ($sid in @('S-1-5-18','S-1-5-32-544')) {
        $identity = New-Object Security.Principal.SecurityIdentifier($sid)
        $acl.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule($identity,'FullControl','ContainerInherit,ObjectInherit','None','Allow')))
    }
    [IO.Directory]::CreateDirectory($folder,$acl) | Out-Null
    $scripts = Join-Path $folder 'scripts'
    [IO.Directory]::CreateDirectory($scripts) | Out-Null
    foreach ($name in $required) { Copy-Item -LiteralPath (Join-Path $PSScriptRoot $name) -Destination $scripts }
    $installedGenerator = Join-Path $folder 'generator'
    [IO.Directory]::CreateDirectory($installedGenerator) | Out-Null
    foreach ($name in @($requiredNames + 'manifest.json')) { Copy-Item -LiteralPath (Join-Path $generator $name) -Destination $installedGenerator }
    foreach ($license in Get-ChildItem -LiteralPath $generator -Filter 'LICENSE*.txt' -File) { Copy-Item -LiteralPath $license.FullName -Destination $installedGenerator }
    $configPath = Join-Path $folder 'maintenance.json'
    @{repository=$Repository;branch=$Branch;mode='startup-exact-version-or-symbol-candidate'} | ConvertTo-Json | Set-Content -LiteralPath $configPath -Encoding UTF8
    $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $worker = Join-Path $scripts 'Invoke-Maintenance.ps1'
    $action = New-ScheduledTaskAction -Execute $ps -Argument ('-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File "{0}" -ConfigPath "{1}"' -f $worker,$configPath) -WorkingDirectory $scripts
    $trigger = New-ScheduledTaskTrigger -AtStartup
    $trigger.Delay = 'PT2M'
    $account = New-ScheduledTaskPrincipal -UserId 'S-1-5-18' -LogonType ServiceAccount -RunLevel Highest
    $settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 15) -RestartCount 2 -RestartInterval (New-TimeSpan -Minutes 5)
    Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Principal $account -Settings $settings -Description 'Comprueba RDP Wrapper tras arrancar Windows; selecciona configuracion exacta o intenta generar un candidato con simbolos y recuperacion.' | Out-Null
    Write-Host "Mantenimiento instalado. Registro y configuracion: $folder"
    Write-Host 'Se ejecutara como SYSTEM 2 minutos despues de cada arranque. Si la version, el formato CRLF sin BOM y el listener son correctos, no reinicia RDP.'
    Write-Host 'Si necesita aplicar un cambio, las sesiones RDP se desconectaran temporalmente.'
    Write-Host 'Para desactivarlo: Disable-ScheduledTask -TaskName RDPWrapper-AutoMaintenance'
    if ($RunNow) { Start-ScheduledTask -TaskName $taskName; Write-Host 'Comprobacion inicial iniciada en segundo plano.' }
}
if ($MyInvocation.InvocationName -ne '.') {
    try { Install-RdpAutoMaintenance }
    catch { Write-Error $_; exit 1 }
}
