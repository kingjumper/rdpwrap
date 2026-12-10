# No real service or Task Scheduler operations. Only temporary fixture files.
param([Parameter(Mandatory=$true)][string]$PackagePath)
$ErrorActionPreference = 'Stop'
$package = (Resolve-Path -LiteralPath $PackagePath).Path
$sourceScript = Join-Path $package 'Actualizar-RDPWrapper.ps1'
$packageIni = Join-Path $package 'rdpwrap.ini'
. $sourceScript
$fixtureRoot = Join-Path ([IO.Path]::GetTempPath()) ('rdpwrap-tests-' + [Guid]::NewGuid().ToString('N'))
[IO.Directory]::CreateDirectory($fixtureRoot) | Out-Null
$script:Passed = 0

function Assert($Condition, [string]$Message) { if (-not $Condition) { throw "ASSERT: $Message" } }
function New-Fixture([string]$Name) {
    $script:RunDir = Join-Path $fixtureRoot $Name
    [IO.Directory]::CreateDirectory($script:RunDir) | Out-Null
    $source = Join-Path $script:RunDir 'new.ini'
    $target = Join-Path $script:RunDir 'installed.ini'
    $backup = Join-Path $script:RunDir 'original.ini'
    Copy-Item -LiteralPath $packageIni -Destination $source
    [IO.File]::WriteAllText($target, 'ORIGINAL-INI')
    Copy-Item -LiteralPath $target -Destination $backup
    $script:TestState = [pscustomobject]@{ Source=$source; Target=$target; Backup=$backup; BackupHash=(Get-FileHash $backup).Hash; Port=3395; Dependents=@('UmRdpService') }
    $script:Operations = New-Object 'Collections.Generic.List[string]'
    $script:HealthFailures = 0
    $script:StopFailures = 0
    $script:TestRunning = $true
    Save-State $script:TestState
}
function Assert-Platform { }
function Get-TargetIni { $script:TestState.Target }
function Get-RunningDependents { 'UmRdpService' }
function Stop-RdpServices {
    $script:Operations.Add('stop')
    if ($script:StopFailures -gt 0) { $script:StopFailures--; throw 'Simulated stop timeout' }
    $script:TestRunning = $false
}
function Start-RdpServices($State) { $script:Operations.Add('start'); $script:TestRunning = $true }
function Wait-RdpListener([int]$Port) {
    $script:Operations.Add('health')
    Assert ($Port -eq 3395) 'Must honor custom RDP port'
    if ($script:HealthFailures -gt 0) { $script:HealthFailures--; throw 'Simulated listener failure' }
    Assert $script:TestRunning 'Service must be started before health check'
}
function Disable-ScheduledTask { param($TaskName,$ErrorAction) $script:Operations.Add('disable-task') }
function Stop-ScheduledTask { param($TaskName,$ErrorAction) $script:Operations.Add('stop-task') }
function Get-ScheduledTask { param($TaskName,$ErrorAction) [pscustomobject]@{State='Ready'} }
function Unregister-ScheduledTask { param($TaskName,$Confirm,$ErrorAction) $script:Operations.Add('remove-task') }
function Complete-Test([string]$Name) { $script:Passed++; Write-Output "PASS: $Name" }
function Get-Result { (Get-Content -Raw (Join-Path $script:RunDir 'completado.json') | ConvertFrom-Json).Status }

New-Fixture 'success'
Invoke-Apply $script:TestState
Assert ((Get-FileHash $script:TestState.Target).Hash -eq $script:ExpectedHash) 'New INI must be installed'
Assert ((Get-Result) -like 'ACTUALIZADO:*') 'Success marker'
Assert (($script:Operations -join ',') -eq 'stop,start,health') 'Stop/change/start/health ordering'
Invoke-Recovery $script:TestState
Assert ((Get-FileHash $script:TestState.Target).Hash -eq $script:ExpectedHash) 'Healthy update must survive watchdog'
Complete-Test 'Successful update + healthy watchdog + custom port'

New-Fixture 'listener-failure'
$script:HealthFailures = 1
try { Invoke-Apply $script:TestState; throw 'Expected failure missing' } catch { Assert ($_.Exception.Message -eq 'Simulated listener failure') 'Original error preserved' }
Assert ([IO.File]::ReadAllText($script:TestState.Target) -eq 'ORIGINAL-INI') 'Listener failure must restore backup'
Assert ((Get-Result) -like 'RESTAURADO:*') 'Rollback marker'
Assert $script:TestRunning 'Service restarted after rollback'
Complete-Test 'Listener failure rolls back automatically'

New-Fixture 'bad-hash'
[IO.File]::AppendAllText($script:TestState.Source,'tampered')
try { Invoke-Apply $script:TestState; throw 'Expected failure missing' } catch { Assert ($_.Exception.Message -like 'El archivo no coincide*') 'Hash rejection' }
Assert ($script:Operations.Count -eq 0) 'Bad package must not stop service'
Assert ((Get-Result) -like 'CANCELADO:*') 'Cancellation marker'
Invoke-Recovery $script:TestState
Assert (-not $script:Operations.Contains('stop')) 'Watchdog must not change cancelled attempt'
Complete-Test 'Tampered INI aborts before service changes'

New-Fixture 'interrupted-worker'
Set-Content (Join-Path $script:RunDir 'cambio-iniciado.txt') 'started'
[IO.File]::WriteAllText($script:TestState.Target,'PARTIAL-WRITE')
$script:TestRunning = $false
Invoke-Recovery $script:TestState
Assert ([IO.File]::ReadAllText($script:TestState.Target) -eq 'ORIGINAL-INI') 'Watchdog restores interrupted copy'
Assert $script:TestRunning 'Watchdog starts service'
Assert (($script:Operations -join ',') -like 'disable-task,stop-task,stop,start,health,*') 'Worker stopped before recovery'
Complete-Test 'Independent watchdog recovers interrupted worker'

New-Fixture 'late-crash'
Invoke-Apply $script:TestState
$script:HealthFailures = 1
Invoke-Recovery $script:TestState
Assert ([IO.File]::ReadAllText($script:TestState.Target) -eq 'ORIGINAL-INI') 'Late crash restores original'
Assert ((Get-Result) -like 'RESTAURADO:*') 'Existing success marker replaced atomically'
Complete-Test 'Late service failure rolls back and replaces marker'

New-Fixture 'locked-target'
$locked = [IO.File]::Open($script:TestState.Target, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
try {
    try { Restore-Original $script:TestState; throw 'Expected failure missing' } catch { Assert ($_.Exception.Message -ne 'Expected failure missing') 'Locked destination must fail copy' }
    Assert ($script:Operations.Contains('start')) 'Start must run even when restore copy fails'
    Assert $script:TestRunning 'Start attempt made after failed copy'
} finally { $locked.Dispose() }
Complete-Test 'Failed restore copy still attempts service restart'

New-Fixture 'stop-timeout'
$script:StopFailures = 1
try { Invoke-Apply $script:TestState; throw 'Expected failure missing' } catch { Assert ($_.Exception.Message -eq 'Simulated stop timeout') 'Stop timeout preserved' }
Assert $script:TestRunning 'Stop timeout recovery starts service'
Assert ([IO.File]::ReadAllText($script:TestState.Target) -eq 'ORIGINAL-INI') 'Stop timeout preserves original'
Complete-Test 'Stop timeout enters recovery'

New-Fixture 'logging-failure'
$logPath = Join-Path $script:RunDir 'resultado.log'
[IO.File]::WriteAllText($logPath,'locked')
$locked = [IO.File]::Open($logPath, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
try {
    $script:HealthFailures = 1
    try { Invoke-Apply $script:TestState } catch { }
    Assert ([IO.File]::ReadAllText($script:TestState.Target) -eq 'ORIGINAL-INI') 'Logging failure must not prevent rollback'
    Assert $script:TestRunning 'Logging failure must not prevent restart'
} finally { $locked.Dispose() }
Complete-Test 'Unavailable log does not block recovery'

Write-Output "All $script:Passed simulated cases passed. Fixtures: $fixtureRoot"
