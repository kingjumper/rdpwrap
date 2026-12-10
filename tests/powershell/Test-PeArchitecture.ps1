$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
. (Join-Path $root 'scripts\Actualizar-RDPWrapper.template.ps1')
$fixture = Join-Path ([IO.Path]::GetTempPath()) ('rdpwrap-pe-' + [Guid]::NewGuid().ToString('N') + '.bin')
function Write-TestPe([uint16]$Machine) {
    $bytes = New-Object byte[] 512
    [BitConverter]::GetBytes([uint16]0x5A4D).CopyTo($bytes,0)
    [BitConverter]::GetBytes([uint32]0x80).CopyTo($bytes,0x3C)
    [BitConverter]::GetBytes([uint32]0x00004550).CopyTo($bytes,0x80)
    [BitConverter]::GetBytes($Machine).CopyTo($bytes,0x84)
    [IO.File]::WriteAllBytes($fixture,$bytes)
}
Write-TestPe 0x8664
if ((Get-PeMachine $fixture) -ne 0x8664) { throw 'AMD64 detection failed' }
Write-TestPe 0xAA64
if ((Get-PeMachine $fixture) -ne 0xAA64) { throw 'ARM64 distinction failed' }
[IO.File]::WriteAllBytes($fixture, [byte[]]@(1,2,3))
try { Get-PeMachine $fixture; throw 'Expected invalid PE rejection' } catch { if ($_.Exception.Message -eq 'Expected invalid PE rejection') { throw } }
Write-Output 'PASS: PE architecture AMD64/ARM64 distinction and truncated-header rejection.'
