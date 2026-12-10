# Builds source artifacts only. Never loads or installs a DLL or changes services.
[CmdletBinding()]
param(
    [ValidateSet('all','x86','x64')][string]$Architecture = 'all',
    [ValidateSet('MSVC','Zig')][string]$Toolchain = 'MSVC',
    [string]$ZigPath,
    [string]$VCToolsVersion,
    [string]$WindowsSdkVersion,
    [switch]$VerifyReproducible
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$source = Join-Path $root 'src-wrapper'
$architectures = if ($Architecture -eq 'all') { @('x86','x64') } else { @($Architecture) }
if (-not (Get-Command python -ErrorAction SilentlyContinue)) { throw 'Python 3 is required for PE validation.' }
$toolInfo = [ordered]@{ name=$Toolchain }

if ($Toolchain -eq 'MSVC') {
    $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
    if (-not (Test-Path -LiteralPath $vswhere)) { throw 'Install VS 2022 Build Tools with Desktop development with C++ and a Windows SDK, or use -Toolchain Zig -ZigPath <zig.exe>.' }
    $vs = & $vswhere -latest -products '*' -version '[17.0,18.0)' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
    if ($LASTEXITCODE -ne 0 -or -not $vs) { throw 'No Visual Studio C++ build tools were found.' }
    $msbuild = Join-Path $vs 'MSBuild\Current\Bin\MSBuild.exe'
    if (-not $VCToolsVersion) { $VCToolsVersion = (Get-Content -Raw -LiteralPath (Join-Path $vs 'VC\Auxiliary\Build\Microsoft.VCToolsVersion.default.txt')).Trim() }
    $sdkInclude = Join-Path ${env:ProgramFiles(x86)} 'Windows Kits\10\Include'
    if (-not $WindowsSdkVersion) {
        $WindowsSdkVersion = (Get-ChildItem -LiteralPath $sdkInclude -Directory | Where-Object { $_.Name -match '^10\.0\.\d+\.\d+$' } | Sort-Object { [version]$_.Name } -Descending | Select-Object -First 1).Name
    }
    if (-not $WindowsSdkVersion) { throw 'No Windows 10/11 SDK was found.' }
    $toolInfo['vc_tools_version'] = $VCToolsVersion
    $toolInfo['windows_sdk_version'] = $WindowsSdkVersion
    $toolInfo['msbuild_version'] = (& $msbuild -nologo -version | Select-Object -Last 1)
} else {
    if ($VerifyReproducible) { throw 'Bit-identical rebuild checking currently uses MSVC /Brepro; Zig output contains ordinary linker timestamps.' }
    if (-not $ZigPath) { $ZigPath = (Get-Command zig -ErrorAction Stop).Source }
    $ZigPath = (Resolve-Path -LiteralPath $ZigPath).Path
    $toolInfo['version'] = (& $ZigPath version | Out-String).Trim()
    if ($LASTEXITCODE -ne 0) { throw 'Could not run the selected Zig compiler.' }
    $toolInfo['compiler_sha256'] = (Get-FileHash -LiteralPath $ZigPath -Algorithm SHA256).Hash.ToLowerInvariant()
}

Push-Location $root
try {
    foreach ($arch in $architectures) {
        $output = Join-Path $root ("build-out\wrapper\" + $Toolchain.ToLowerInvariant() + "\$arch")
        [IO.Directory]::CreateDirectory($output) | Out-Null
        $dll = Join-Path $output 'rdpwrap.dll'
        $passes = if ($VerifyReproducible) { 2 } else { 1 }
        $firstHash = $null
        for ($pass = 1; $pass -le $passes; $pass++) {
            if ($Toolchain -eq 'MSVC') {
                $platform = if ($arch -eq 'x86') { 'Win32' } else { 'x64' }
                $arguments = @((Join-Path $source 'RDPWrap.vcxproj'), '/nologo', '/m', '/t:Rebuild', '/p:Configuration=Release', "/p:Platform=$platform", '/p:PlatformToolset=v143', "/p:VCToolsVersion=$VCToolsVersion", "/p:WindowsTargetPlatformVersion=$WindowsSdkVersion", "/p:OutDir=$output\", "/p:IntDir=$output\obj\")
                & $msbuild @arguments
            } else {
                $target = if ($arch -eq 'x86') { 'x86-windows-gnu' } else { 'x86_64-windows-gnu' }
                $arguments = @('c++','-target',$target,'-std=c++11','-fms-extensions','-Wno-writable-strings','-O2','-DNDEBUG','-DUNICODE','-D_UNICODE','-DWIN32','-shared','src-wrapper\RDPWrap.cpp','src-wrapper\IniFile.cpp','src-wrapper\dllmain.cpp','src-wrapper\Export.def','-o',$dll)
                & $ZigPath @arguments
            }
            if ($LASTEXITCODE -ne 0) { throw "$Toolchain build failed for $arch." }
            $hash = (Get-FileHash -LiteralPath $dll -Algorithm SHA256).Hash.ToLowerInvariant()
            if ($pass -eq 1) { $firstHash = $hash }
            elseif ($hash -ne $firstHash) { throw 'Repeat build was not bit-identical. Do not report reproducibility as verified.' }
        }
        $inspection = & python (Join-Path $source 'verify_pe.py') $dll --architecture $arch
        if ($LASTEXITCODE -ne 0) { throw "PE/export verification failed for $arch." }
        $binary = ($inspection | Out-String) | ConvertFrom-Json
        $sourceHashes = [ordered]@{}
        foreach ($file in (Get-ChildItem -LiteralPath $source -File | Where-Object { $_.Extension -in @('.cpp','.h','.def','.vcxproj') } | Sort-Object Name)) {
            $sourceHashes[$file.Name] = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
        }
        $manifest = [ordered]@{
            schema_version=1; implementation='stascorp-cpp-with-documented-build-portability-changes'
            upstream_commit='a5c64a43319e4e375b391ad42c41504bcb349b4a'; architecture=$arch
            toolchain=$toolInfo; reproducible_rebuild_verified=[bool]$VerifyReproducible
            runtime_rdp_tested=$false; source_sha256=$sourceHashes; binary=$binary
        }
        $manifest | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $output 'manifest.json') -Encoding UTF8
        Copy-Item -LiteralPath (Join-Path $source 'LICENSE') -Destination $output -Force
        Copy-Item -LiteralPath (Join-Path $source 'SOURCE.md') -Destination $output -Force
        Write-Output "Built and inspected $dll; SHA256=$hash"
    }
} finally { Pop-Location }
