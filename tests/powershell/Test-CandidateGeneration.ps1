# Pure configuration validation and simulated generator failures. No real DLL analysis or services.
$ErrorActionPreference = 'Stop'
$testRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
. (Join-Path $testRoot 'scripts\Generate-Candidate.ps1')
$script:CandidateTestCount = 0
function Assert-CandidateTest($Condition,[string]$Message) { if (-not $Condition) { throw "ASSERT: $Message" } }
function Expect-CandidateFailure([scriptblock]$Action,[string]$Message) {
    $failed = $false
    try { & $Action | Out-Null } catch { $failed = $true }
    Assert-CandidateTest $failed $Message
    $script:CandidateTestCount++
}
$base = @'
; preserve this comment
[Main]
Updated=2026-12-09
[PatchCodes]
jmpshort=EB
mov_eax_1_nop_2=B8010000009090
CDefPolicy_Query_eax_rcx=B80001000089813806000090
'@
$candidate = @'
[10.0.19041.7940]
LocalOnlyPatch.x64=1
LocalOnlyOffset.x64=93051
LocalOnlyCode.x64=jmpshort
SingleUserPatch.x64=1
SingleUserOffset.x64=1846B
SingleUserCode.x64=mov_eax_1_nop_2
DefPolicyPatch.x64=1
DefPolicyOffset.x64=1F455
DefPolicyCode.x64=CDefPolicy_Query_eax_rcx
SLInitHook.x64=1
SLInitOffset.x64=29F1C
SLInitFunc.x64=New_CSLQuery_Initialize

[10.0.19041.7940-SLInit]
bServerSku.x64=1260A8
bRemoteConnAllowed.x64=1260BC
bFUSEnabled.x64=1260C8
bAppServerAllowed.x64=1260B4
bMultimonAllowed.x64=1260C0
lMaxUserSessions.x64=1260AC
ulMaxDebugSessions.x64=1260C4
bInitialized.x64=1260A4
'@
$merged = Merge-RdpGeneratedCandidate -BaseText $base -GeneratedText $candidate -Version '10.0.19041.7940' -ImageSize 0x200000
$parsed = ConvertFrom-RdpCandidateIni $merged
Assert-CandidateTest ($parsed.Sections.Count -eq 4) 'Expected original globals and exact two candidate sections'
Assert-CandidateTest ($merged.Contains('; preserve this comment')) 'Preserve original comments'
$script:CandidateTestCount++
Expect-CandidateFailure { Merge-RdpGeneratedCandidate $base ($candidate + "`nERROR: SingleUserPatch not found") '10.0.19041.7940' 0x200000 } 'Exit-zero ERROR output must fail'
Expect-CandidateFailure { Merge-RdpGeneratedCandidate $base 'Symbol not found' '10.0.19041.7940' 0x200000 } 'Missing symbols must fail'
Expect-CandidateFailure { Merge-RdpGeneratedCandidate $base '' '10.0.19041.7940' 0x200000 } 'Empty redirected output must fail even after an exit-zero process'
Expect-CandidateFailure { Merge-RdpGeneratedCandidate $base ($candidate.Replace('7940','7811')) '10.0.19041.7940' 0x200000 } 'Different DLL version must fail'
Expect-CandidateFailure { Merge-RdpGeneratedCandidate $base ($candidate.Replace('.x64','.x86')) '10.0.19041.7940' 0x200000 } 'Wrong architecture must fail'
Expect-CandidateFailure { Merge-RdpGeneratedCandidate $base ($candidate.Replace('LocalOnlyOffset.x64=93051','LocalOnlyOffset.x64=FFFFFF')) '10.0.19041.7940' 0x200000 } 'Offset outside image must fail'
Expect-CandidateFailure { Merge-RdpGeneratedCandidate $base ($candidate.Replace('bInitialized.x64=1260A4','')) '10.0.19041.7940' 0x200000 } 'Incomplete SLInit must fail'
Expect-CandidateFailure { Merge-RdpGeneratedCandidate ($base.Replace('jmpshort=EB','jmpshort=E')) $candidate '10.0.19041.7940' 0x200000 } 'Invalid PatchCode bytes must fail'
Expect-CandidateFailure { Merge-RdpGeneratedCandidate $base ($candidate.Replace('LocalOnlyCode.x64=jmpshort','LocalOnlyCode.x64=unknown')) '10.0.19041.7940' 0x200000 } 'Unknown PatchCode must fail'
Expect-CandidateFailure { Merge-RdpGeneratedCandidate $merged ($candidate.Replace('LocalOnlyOffset.x64=93051','LocalOnlyOffset.x64=93052')) '10.0.19041.7940' 0x200000 } 'Conflicting existing candidate must fail'
Expect-CandidateFailure { ConvertFrom-RdpCandidateIni ($candidate + "`n[10.0.19041.7940]`nLocalOnlyPatch.x64=1") } 'Duplicate sections must fail'
$x86Base = $base + "`n[10.0.19041.7940]`nLocalOnlyPatch.x86=1`nLocalOnlyOffset.x86=123`nLocalOnlyCode.x86=jmpshort`n"
$both = ConvertFrom-RdpCandidateIni (Merge-RdpGeneratedCandidate $x86Base $candidate '10.0.19041.7940' 0x200000)
Assert-CandidateTest ($both.Sections['10.0.19041.7940'].Values.Contains('LocalOnlyPatch.x86')) 'Existing x86 values preserved'
Assert-CandidateTest ($both.Sections['10.0.19041.7940'].Values.Contains('LocalOnlyPatch.x64')) 'Absent x64 values added'
$script:CandidateTestCount++

$fullBase = [IO.File]::ReadAllText((Join-Path $testRoot 'rdpwrap.ini'))
$fullMerged = Merge-RdpGeneratedCandidate $fullBase $candidate '10.0.19041.7940' 0x200000
Assert-CandidateTest ((ConvertFrom-RdpCandidateIni $fullMerged).Sections.Contains('10.0.19041.7940-SLInit')) 'Full maintained INI must parse and retain matching candidate'
$script:CandidateTestCount++

# Manifest validation rejects tampering before anything can be executed.
$fixture = Join-Path ([IO.Path]::GetTempPath()) ('rdpwrap-generator-test-' + [Guid]::NewGuid().ToString('N'))
[IO.Directory]::CreateDirectory($fixture) | Out-Null
$files = @('RDPWrapOffsetFinder.exe','dbghelp.dll','symsrv.dll','symsrv.yes') | ForEach-Object {
    [IO.File]::WriteAllText((Join-Path $fixture $_), 'synthetic fixture only')
    @{name=$_; sha256=(Get-FileHash -LiteralPath (Join-Path $fixture $_)).Hash}
}
@{schema_version=1;mode='symbols-only';upstream_commit=$script:RdpCandidateGeneratorCommit;files=@($files)} | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $fixture 'manifest.json') -Encoding UTF8
$resolved = Get-RdpGeneratorExecutable -Directory $fixture
Assert-CandidateTest ($resolved -eq (Join-Path $fixture 'RDPWrapOffsetFinder.exe')) 'Valid manifest resolves expected executable without running it'
$script:CandidateTestCount++
[IO.File]::AppendAllText($resolved,'tamper')
Expect-CandidateFailure { Get-RdpGeneratorExecutable -Directory $fixture } 'Tampered binary must fail'
Write-Output "PASS: $script:CandidateTestCount candidate-generation validation cases. No executable, service or task was run."
