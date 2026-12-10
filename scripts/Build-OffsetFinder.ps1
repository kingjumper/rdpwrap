# Build/package only; never runs the resulting generator or changes services.
[CmdletBinding()]
param([string]$DebuggerDirectory)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$buildDir = Join-Path $root 'build-out\offsetfinder-cmake'
$out = Join-Path $root 'build-out\generator'
& cmake -S (Join-Path $root 'src-offsetfinder') -B $buildDir -G 'Visual Studio 17 2022' -A x64
if ($LASTEXITCODE -ne 0) { throw 'OffsetFinder CMake configure failed.' }
& cmake --build $buildDir --config Release --parallel 2
if ($LASTEXITCODE -ne 0) { throw 'OffsetFinder build failed.' }
if (-not $DebuggerDirectory) { $DebuggerDirectory = Join-Path ${env:ProgramFiles(x86)} 'Windows Kits\10\Debuggers\x64' }
foreach ($name in @('dbghelp.dll','symsrv.dll')) {
    $debuggerDll = Join-Path $DebuggerDirectory $name
    if (-not (Test-Path -LiteralPath $debuggerDll -PathType Leaf)) {
        throw "Missing SDK Debugging Tools x64/$name. Install the Windows SDK Debugging Tools component or pass -DebuggerDirectory. No ready generator package was produced."
    }
    $signature = Get-AuthenticodeSignature -LiteralPath $debuggerDll
    if ($signature.Status -ne [System.Management.Automation.SignatureStatus]::Valid -or
        -not $signature.SignerCertificate -or
        $signature.SignerCertificate.Subject -notmatch '(^|,\s*)O=Microsoft Corporation(,|$)') {
        throw "SDK Debugging Tools x64/$name must have a valid Authenticode signature from Microsoft Corporation. No ready generator package was produced."
    }
}
[IO.Directory]::CreateDirectory($out) | Out-Null
Copy-Item -LiteralPath (Join-Path $buildDir 'Release\RDPWrapOffsetFinder.exe') -Destination $out -Force
foreach ($name in @('dbghelp.dll','symsrv.dll')) { Copy-Item -LiteralPath (Join-Path $DebuggerDirectory $name) -Destination $out -Force }
Copy-Item -LiteralPath (Join-Path $root 'src-offsetfinder\LICENSE') -Destination (Join-Path $out 'LICENSE-OffsetFinder.txt') -Force
Copy-Item -LiteralPath (Join-Path $buildDir '_deps\zydis-src\LICENSE') -Destination (Join-Path $out 'LICENSE-Zydis.txt') -Force
Copy-Item -LiteralPath (Join-Path $buildDir '_deps\zydis-src\dependencies\zycore\LICENSE') -Destination (Join-Path $out 'LICENSE-Zycore.txt') -Force
# This file instructs SymSrv to accept retrieval from the configured symbol store.
[IO.File]::WriteAllText((Join-Path $out 'symsrv.yes'), '')
$files = @('RDPWrapOffsetFinder.exe','dbghelp.dll','symsrv.dll','symsrv.yes') | ForEach-Object {
    @{ name = $_; sha256 = (Get-FileHash -LiteralPath (Join-Path $out $_) -Algorithm SHA256).Hash }
}
@{ schema_version=1; mode='symbols-only'; upstream_commit='47b624bf0d2b6e13573e50152b0398eca9fac4ed'; files=@($files) } |
    ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $out 'manifest.json') -Encoding UTF8
Write-Output "Symbol-assisted generator package: $out"
