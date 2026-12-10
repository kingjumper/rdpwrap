# Synthetic metadata and fixture files only. No real services/tasks or network requests.
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
. (Join-Path $root 'scripts\Update-RDPWrapper.ps1')
$script:Passed = 0
function Assert($Condition,[string]$Message) { if (-not $Condition) { throw "ASSERT: $Message" } }
function Expect-Error([scriptblock]$Action,[string]$Pattern) {
    try { & $Action | Out-Null; throw 'EXPECTED_ERROR_MISSING' }
    catch { if ($_.Exception.Message -notlike $Pattern) { throw } }
}
function Pass([string]$Name) { $script:Passed++; Write-Output "PASS: $Name" }
$fileInfo = [pscustomobject]@{ FileMajorPart=10; FileMinorPart=0; FileBuildPart=19041; FilePrivatePart=7940; FileVersion='10.0.19041.7811' }
$windowsInfo = [pscustomobject]@{ CurrentBuildNumber='19045'; UBR=7940 }
$script:Detection = ConvertTo-RdpDetection $windowsInfo $fileInfo 0x8664
Assert ($script:Detection.WindowsBuild -eq '19045' -and $script:Detection.WindowsUBR -eq 7940) 'OS build/UBR kept separately'
Assert ($script:Detection.TermsrvVersion -eq '10.0.19041.7940') 'Must use numeric DLL components, not stale FileVersion string'
Assert ($script:Detection.Architecture -eq 'x64') 'AMD64 detection'
Pass 'OS/DLL versions are separate and numeric DLL components win'

$iniText = "[Main]`r`nUpdated=2026-12-09`r`n[PatchCodes]`r`nnop=90`r`n[10.0.19041.7940]`r`nSingleUserPatch.x64=1`r`nSingleUserOffset.x64=10`r`nSingleUserCode.x64=nop`r`n"
$script:Bytes = [Text.Encoding]::UTF8.GetBytes($iniText)
$entry = [pscustomobject]@{ version='10.0.19041.7940'; architecture='x64'; status='candidate'; tested=$false; source='https://github.com/stascorp/rdpwrap/issues/4584' }
$script:Catalog = [pscustomobject]@{ schema_version=1; ini_file='rdpwrap.ini'; ini_sha256=(Get-RdpSha256 $script:Bytes); entries=@($entry) }
$selected = Select-RdpCatalogEntry $script:Catalog $script:Detection
Assert ($selected.status -eq 'candidate' -and -not $selected.tested) 'Candidate status retained accurately'
Pass 'Exact candidate entry selected'

$other = ConvertTo-RdpDetection $windowsInfo ([pscustomobject]@{FileMajorPart=10;FileMinorPart=0;FileBuildPart=19041;FilePrivatePart=7941}) 0x8664
Expect-Error { Select-RdpCatalogEntry $script:Catalog $other } 'No existe soporte exacto*'
Pass 'Neighboring DLL version is rejected without fallback'

foreach ($machine in @(0x014C,0xAA64)) {
    $unsupported = ConvertTo-RdpDetection $windowsInfo $fileInfo $machine
    Expect-Error { Select-RdpCatalogEntry $script:Catalog $unsupported } 'Arquitectura*no soportada*'
}
Pass 'x86 and ARM64 rejected for x64 updater'

$script:Catalog.entries = @($entry,$entry)
Expect-Error { Select-RdpCatalogEntry $script:Catalog $script:Detection } '*entradas duplicadas*'
$script:Catalog.entries = @($entry)
Pass 'Duplicate catalog pair rejected'

$script:Data = [pscustomobject]@{Catalog=$script:Catalog; IniBytes=$script:Bytes; Origin='fixture'; Commit=$null}
Assert-RdpUpdateData $script:Data $script:Detection | Out-Null
$script:Data.IniBytes = [Text.Encoding]::UTF8.GetBytes($iniText + ';tamper')
Expect-Error { Assert-RdpUpdateData $script:Data $script:Detection } '*SHA-256*no coincide*'
$script:Data.IniBytes = $script:Bytes
Pass 'Tampered INI hash rejected'

# Reject unsafe configuration content even when its publisher can update the catalog hash.
Assert-RdpIniSafety $script:Bytes
Assert-RdpIniSafety ([IO.File]::ReadAllBytes((Join-Path $root 'rdpwrap.ini')))
Pass 'Maintained INI and ordinary fixture pass safety checks'
foreach ($log in @('rdpwrap.txt','\rdpwrap.txt')) {
    Assert-RdpIniSafety ([Text.Encoding]::UTF8.GetBytes($iniText.Replace('Updated=2026-12-09',"LogFile=$log")))
}
foreach ($log in @('\\example.invalid\share\log.txt','\\?\C:\log.txt','https://example.invalid/log','C:\Windows\arbitrary.txt','..\log.txt')) {
    $unsafe = [Text.Encoding]::UTF8.GetBytes($iniText.Replace('Updated=2026-12-09',"LogFile=$log"))
    Expect-Error { Assert-RdpIniSafety $unsafe } 'LogFile solo permite*'
}
Pass 'Remote and arbitrary log paths are rejected; fixed local names remain accepted'
$unsafeData = [pscustomobject]@{
    IniBytes=$unsafe
    Catalog=[pscustomobject]@{schema_version=1;ini_file='rdpwrap.ini';ini_sha256=(Get-RdpSha256 $unsafe);entries=@($entry)}
}
Expect-Error { Assert-RdpUpdateData $unsafeData $script:Detection } 'LogFile solo permite*'
Pass 'Matching catalog hash does not bypass INI safety validation'
foreach ($field in @((('N' * 255) + '=x'), ('Name=' + ('V' * 254)))) {
    $unsafe = [Text.Encoding]::UTF8.GetBytes($iniText.Replace('Updated=2026-12-09',$field))
    Expect-Error { Assert-RdpIniSafety $unsafe } '*demasiado largo*'
}
$unsafe = [Text.Encoding]::UTF8.GetBytes($iniText.Replace('[Main]',('[' + ('S' * 255) + ']')))
Expect-Error { Assert-RdpIniSafety $unsafe } '*demasiado larga*'
Pass 'Oversized section names and raw fields are rejected'
$unsafe = [Text.Encoding]::UTF8.GetBytes($iniText.Replace('Updated=2026-12-09',"Updated=2026-12-09`nUpdated=2026-12-10"))
Expect-Error { Assert-RdpIniSafety $unsafe } '*clave duplicada*'
$unsafe = [Text.Encoding]::UTF8.GetBytes($iniText + [char]0)
Expect-Error { Assert-RdpIniSafety $unsafe } '*bytes de control*'
Pass 'Duplicate keys and embedded controls are rejected'

foreach ($prefix in @("#comment=value`r`n", " ;comment=value`r`n")) {
    $unsafe = [Text.Encoding]::UTF8.GetBytes($prefix + $iniText)
    Expect-Error { Assert-RdpIniSafety $unsafe } '*comentario ambiguo*'
}
$unsafe = [Text.Encoding]::UTF8.GetBytes($iniText.Replace('[Main]',' [Main] '))
Expect-Error { Assert-RdpIniSafety $unsafe } '*encabezados*espacios exteriores*'
Pass 'Legacy parser ambiguities are rejected before deployment'

$lfText = $iniText.Replace("`r`n","`n")
$lfBytes = [Text.Encoding]::UTF8.GetBytes($lfText)
$sourceHash = Get-RdpSha256 $lfBytes
$delivered = ConvertTo-RdpLegacyIniBytes $lfBytes
Assert ($delivered -is [byte[]]) 'Conversion must return one byte array'
Assert ([Text.Encoding]::UTF8.GetString($delivered) -ceq $iniText) 'Legacy bytes retain content with CRLF'
Assert ((Get-RdpSha256 $lfBytes) -eq $sourceHash) 'Source bytes must remain unchanged'
Assert ((Get-RdpSha256 $delivered) -ne $sourceHash) 'Delivered bytes need their own hash'
Pass 'LF conversion preserves source identity and gives delivered CRLF bytes a distinct hash'

$mixed = [Text.Encoding]::UTF8.GetBytes(([string][char]0xFEFF + "[Main]`rUpdated=2026-12-09`n[PatchCodes]`r`nnop=90"))
$normalized = ConvertTo-RdpLegacyIniBytes $mixed
Assert ([Text.Encoding]::UTF8.GetString($normalized) -ceq "[Main]`r`nUpdated=2026-12-09`r`n[PatchCodes]`r`nnop=90") 'Mixed newlines normalize without a BOM'
Assert ((Get-RdpSha256 (ConvertTo-RdpLegacyIniBytes $normalized)) -eq (Get-RdpSha256 $normalized)) 'Normalization is idempotent'
Pass 'Mixed newlines and BOM normalize once without changing INI content'

$script:Catalog.entries[0].tested = $true
Expect-Error { Select-RdpCatalogEntry $script:Catalog $script:Detection } '*estado y la marca tested*'
$script:Catalog.entries[0].tested = $false
Pass 'Contradictory test status rejected'

$fixture = Join-Path ([IO.Path]::GetTempPath()) ('rdpwrap-auto-tests-' + [Guid]::NewGuid().ToString('N'))
[IO.Directory]::CreateDirectory($fixture) | Out-Null
$script:Catalog | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $fixture 'catalog.json') -Encoding UTF8
[IO.File]::WriteAllBytes((Join-Path $fixture 'rdpwrap.ini'),$script:Bytes)
$offline = Get-RdpUpdateData -LocalRoot $fixture
Assert ((Get-RdpSha256 $offline.IniBytes) -eq $script:Catalog.ini_sha256) 'Offline file bytes preserved'
Assert ([IO.Path]::IsPathRooted($offline.Origin)) 'Offline root normalized to absolute path'
Pass 'Offline data source resolved and verified'

# Mock only the external boundaries. No call below can schedule a task or touch a service.
$script:ApplyCalls = 0
function Get-RdpDetectedSystem { return $script:Detection }
function Assert-RdpAdministrator { }
function Invoke-RdpPreparedUpdate($Data,$Detection,$Entry) { $script:ApplyCalls++ }
$check = Invoke-RdpAutoUpdate -LocalRoot $fixture
Assert ($script:ApplyCalls -eq 0 -and -not $check.ApplyRequested) 'Default Check cannot reach apply staging'
Pass 'Default mode remains read-only'

[IO.File]::AppendAllText((Join-Path $fixture 'rdpwrap.ini'),';tamper')
Expect-Error { Invoke-RdpAutoUpdate -DoApply -LocalRoot $fixture } '*SHA-256*no coincide*'
Assert ($script:ApplyCalls -eq 0) 'Hash failure must occur before apply staging'
[IO.File]::WriteAllBytes((Join-Path $fixture 'rdpwrap.ini'),$script:Bytes)
$saved = $script:Detection
$script:Detection = $other
Expect-Error { Invoke-RdpAutoUpdate -DoApply -LocalRoot $fixture } 'No existe soporte exacto*'
Assert ($script:ApplyCalls -eq 0) 'Missing version must occur before apply staging'
$script:Detection = $saved
Pass 'Hash failure and missing support cannot reach apply'

$applyResult = Invoke-RdpAutoUpdate -DoApply -LocalRoot $fixture
Assert ($script:ApplyCalls -eq 1 -and $applyResult.ApplyRequested) 'Validated exact data reaches mocked staging once'
Pass 'Validated request reaches apply boundary once'

$script:GenerationCalls = 0
$script:FailGeneration = $false
function Invoke-RdpGenerateMissing($Data,$Detection) {
    $script:GenerationCalls++
    if ($script:FailGeneration) { throw 'Simulated missing symbols' }
    $generatedBytes = [Text.Encoding]::UTF8.GetBytes($iniText.Replace('10.0.19041.7940',$Detection.TermsrvVersion))
    $generatedEntry = [pscustomobject]@{version=$Detection.TermsrvVersion;architecture='x64';status='generated-unverified';tested=$false;source='https://github.com/llccd/RDPWrapOffsetFinder'}
    $generatedCatalog = [pscustomobject]@{schema_version=1;ini_file='rdpwrap.ini';ini_sha256=(Get-RdpSha256 $generatedBytes);entries=@($generatedEntry)}
    return [pscustomobject]@{Catalog=$generatedCatalog;IniBytes=$generatedBytes;Origin='fixture-generated';Commit=$null}
}
$script:Detection = $other
Expect-Error { Invoke-RdpAutoUpdate -DoGenerateMissing -LocalRoot $fixture } 'No existe soporte exacto*'
Assert ($script:GenerationCalls -eq 0 -and $script:ApplyCalls -eq 1) 'Check mode must not generate or apply even with generation switch'
Pass 'Read-only Check never generates candidates'

$script:FailGeneration = $true
Expect-Error { Invoke-RdpAutoUpdate -DoApply -DoGenerateMissing -LocalRoot $fixture } 'Simulated missing symbols'
Assert ($script:GenerationCalls -eq 1 -and $script:ApplyCalls -eq 1) 'Generation failure must not reach apply'
Pass 'Missing symbols abort before service staging'

$script:FailGeneration = $false
$generatedResult = Invoke-RdpAutoUpdate -DoApply -DoGenerateMissing -LocalRoot $fixture
Assert ($script:GenerationCalls -eq 2 -and $script:ApplyCalls -eq 2) 'Generated and validated candidate reaches staging once'
Assert ($generatedResult.Status -eq 'generated-unverified') 'Generated candidate must not become tested'
Pass 'Opt-in generation revalidates candidate and retains unverified status'

[IO.File]::AppendAllText((Join-Path $fixture 'rdpwrap.ini'),';tamper')
Expect-Error { Invoke-RdpAutoUpdate -DoApply -DoGenerateMissing -LocalRoot $fixture } '*SHA-256*no coincide*'
Assert ($script:GenerationCalls -eq 2 -and $script:ApplyCalls -eq 2) 'Tampered baseline rejected before generator and apply'
[IO.File]::WriteAllBytes((Join-Path $fixture 'rdpwrap.ini'),$script:Bytes)
$script:Detection = $saved
Pass 'Tampered base INI rejected before generation'

# Record remote URLs without making a network call, to verify immutable commit binding.
$script:Urls = New-Object 'Collections.Generic.List[string]'
$script:Commit = '0123456789abcdef0123456789abcdef01234567'
function Get-RdpGithubBytes([Uri]$Uri) {
    $script:Urls.Add($Uri.AbsoluteUri)
    if ($Uri.Host -eq 'api.github.com') { return ,[Text.Encoding]::UTF8.GetBytes(('{"sha":"' + $script:Commit + '"}')) }
    if ($Uri.AbsolutePath.EndsWith('/catalog.json')) { return ,[Text.Encoding]::UTF8.GetBytes(($script:Catalog | ConvertTo-Json -Depth 5)) }
    return ,$script:Bytes
}
$remote = Get-RdpUpdateData -Repo 'kingjumper/rdpwrap' -Ref 'codex/test branch'
Assert ($script:Urls.Count -eq 3) 'Exactly commit, catalog and INI data requests'
Assert ($script:Urls[0] -like '*commits/codex%2Ftest%20branch') 'Branch name URL-encoded'
Assert ($script:Urls[1] -eq "https://raw.githubusercontent.com/kingjumper/rdpwrap/$script:Commit/catalog.json") 'Catalog pinned to commit'
Assert ($script:Urls[2] -eq "https://raw.githubusercontent.com/kingjumper/rdpwrap/$script:Commit/rdpwrap.ini") 'INI pinned to same commit'
Assert ($remote.Commit -eq $script:Commit) 'Commit preserved in provenance'
Pass 'Both remote data files pinned to immutable SHA; no executable download'

Write-Output "All $script:Passed autodetection cases passed. Fixtures: $fixture"
