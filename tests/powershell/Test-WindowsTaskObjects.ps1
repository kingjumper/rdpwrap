# Creates task DEFINITIONS only. Never registers or starts a task.
$ErrorActionPreference = 'Stop'
Import-Module ScheduledTasks
$taskPrincipal = New-ScheduledTaskPrincipal -UserId 'S-1-5-18' -LogonType ServiceAccount -RunLevel Highest
$settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 3)
$action = New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -Argument '-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File "C:\ProgramData\RDPWrapper-AutoFix-test\Actualizar-RDPWrapper.ps1" -Mode Apply' -WorkingDirectory 'C:\ProgramData\RDPWrapper-AutoFix-test'
$trigger = New-ScheduledTaskTrigger -Once -At (Get-Date).AddSeconds(30)
$taskDefinition = New-ScheduledTask -Action $action -Principal $taskPrincipal -Settings $settings -Trigger $trigger
if ($taskDefinition.Principal.UserId -notin @('SYSTEM','S-1-5-18','NT AUTHORITY\SYSTEM')) { throw 'Incorrect principal' }
if ($taskDefinition.Settings.ExecutionTimeLimit -ne 'PT3M') { throw 'Incorrect timeout' }
Write-Output 'PASS: Windows accepts SYSTEM/service-account task definition and 3-minute timeout (not registered).'

$path = Join-Path ([IO.Path]::GetTempPath()) ('rdpwrap-acl-test-' + [Guid]::NewGuid().ToString('N'))
$acl = New-Object Security.AccessControl.DirectorySecurity
$acl.SetAccessRuleProtection($true, $false)
foreach ($sid in @('S-1-5-18','S-1-5-32-544')) {
    $account = New-Object Security.Principal.SecurityIdentifier($sid)
    $rule = New-Object Security.AccessControl.FileSystemAccessRule($account,'FullControl','ContainerInherit,ObjectInherit','None','Allow')
    $acl.AddAccessRule($rule)
}
[IO.Directory]::CreateDirectory($path, $acl) | Out-Null
$actual = Get-Acl -LiteralPath $path
if (-not $actual.AreAccessRulesProtected -or @($actual.Access).Count -ne 2) { throw 'Unexpected directory ACL' }
Write-Output 'PASS: Restricted staging folder creation works on Windows PowerShell 5.1.'
