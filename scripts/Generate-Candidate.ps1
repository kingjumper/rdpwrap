# Symbols-only generation helper. Dot-source to load functions; never touches services/tasks.
$script:RdpCandidateScriptDirectory = $PSScriptRoot
$script:RdpCandidateGeneratorCommit = '47b624bf0d2b6e13573e50152b0398eca9fac4ed'

function ConvertFrom-RdpCandidateIni([string]$Text, [string]$Label = 'INI') {
    $sections = New-Object Collections.Specialized.OrderedDictionary([StringComparer]::OrdinalIgnoreCase)
    $preamble = New-Object 'Collections.Generic.List[string]'
    $current = $null
    foreach ($line in (($Text.TrimStart([char]0xFEFF) -replace "`r`n", "`n" -replace "`r", "`n") -split "`n")) {
        $clean = $line.Trim()
        if ($clean -match '^\[([^\]]+)\]$') {
            $name = $Matches[1]
            if ($sections.Contains($name)) { throw "${Label}: seccion duplicada [$name]." }
            $current = [pscustomobject]@{
                Name = $name
                Values = (New-Object Collections.Specialized.OrderedDictionary([StringComparer]::OrdinalIgnoreCase))
                Lines = (New-Object 'Collections.Generic.List[string]')
            }
            $sections.Add($name, $current)
            $current.Lines.Add($line)
            continue
        }
        if ($null -ne $current) { $current.Lines.Add($line) } else { $preamble.Add($line) }
        if (-not $clean -or $clean.StartsWith(';') -or $clean.StartsWith('#')) { continue }
        if ($null -eq $current -or $clean -notmatch '^([^=]+)=(.*)$') { throw "${Label}: salida incompleta o no reconocida: $clean" }
        $key = $Matches[1].Trim()
        $value = $Matches[2].Trim()
        if (-not $key -or -not $value -or $current.Values.Contains($key)) { throw "${Label}: clave vacia o duplicada: $key" }
        $current.Values.Add($key, $value)
    }
    return [pscustomobject]@{ Sections=$sections; Preamble=$preamble }
}

function Get-RdpCandidateDllInfo([string]$Path) {
    $resolved = (Resolve-Path -LiteralPath $Path -ErrorAction Stop).Path
    $reader = New-Object IO.BinaryReader([IO.File]::OpenRead($resolved))
    try {
        if ($reader.BaseStream.Length -lt 64 -or $reader.ReadUInt16() -ne 0x5A4D) { throw 'Cabecera MZ invalida.' }
        $reader.BaseStream.Position = 0x3C
        $offset = $reader.ReadUInt32()
        if ($offset -gt ($reader.BaseStream.Length - 84)) { throw 'Cabecera PE incompleta.' }
        $reader.BaseStream.Position = $offset
        if ($reader.ReadUInt32() -ne 0x4550 -or $reader.ReadUInt16() -ne 0x8664) { throw 'La generacion automatica admite DLL AMD64/x64 solamente.' }
        $reader.BaseStream.Position = $offset + 24
        if ($reader.ReadUInt16() -ne 0x20B) { throw 'La DLL no tiene cabecera PE32+.' }
        $reader.BaseStream.Position = $offset + 24 + 56
        $imageSize = $reader.ReadUInt32()
        if ($imageSize -lt 4096) { throw 'SizeOfImage invalido.' }
    } finally { $reader.Dispose() }
    $v = (Get-Item -LiteralPath $resolved).VersionInfo
    $version = '{0}.{1}.{2}.{3}' -f $v.FileMajorPart,$v.FileMinorPart,$v.FileBuildPart,$v.FilePrivatePart
    return [pscustomobject]@{ Path=$resolved; Version=$version; Architecture='x64'; ImageSize=$imageSize; Sha256=(Get-FileHash -LiteralPath $resolved -Algorithm SHA256).Hash }
}

function Merge-RdpGeneratedCandidate {
    param([string]$BaseText, [string]$GeneratedText, [string]$Version, [uint32]$ImageSize)
    if ($Version -notmatch '^\d+\.\d+\.\d+\.\d+$') { throw 'Version de DLL invalida.' }
    if ($GeneratedText -match '(?im)^\s*(ERROR\s*:|Symbol not found)') { throw 'El generador informo simbolos o patrones faltantes.' }
    $base = ConvertFrom-RdpCandidateIni -Text $BaseText -Label 'INI base'
    $candidate = ConvertFrom-RdpCandidateIni -Text $GeneratedText -Label 'Candidato'
    if ($candidate.Sections.Count -ne 2 -or -not $candidate.Sections.Contains($Version) -or -not $candidate.Sections.Contains("$Version-SLInit")) {
        throw 'La salida debe contener solamente las dos secciones de la version exacta.'
    }
    if (-not $base.Sections.Contains('PatchCodes')) { throw 'Falta [PatchCodes] en el INI base.' }
    $codes = $base.Sections['PatchCodes'].Values
    $main = $candidate.Sections[$Version].Values
    $sl = $candidate.Sections["$Version-SLInit"].Values
    $allowedMain = @('LocalOnlyPatch.x64','LocalOnlyOffset.x64','LocalOnlyCode.x64','SingleUserPatch.x64','SingleUserOffset.x64','SingleUserCode.x64','DefPolicyPatch.x64','DefPolicyOffset.x64','DefPolicyCode.x64','SLInitHook.x64','SLInitOffset.x64','SLInitFunc.x64')
    $requiredSl = @('bServerSku.x64','bRemoteConnAllowed.x64','bFUSEnabled.x64','bAppServerAllowed.x64','bMultimonAllowed.x64','lMaxUserSessions.x64','ulMaxDebugSessions.x64','bInitialized.x64')
    if ($main.Count -ne $allowedMain.Count -or $sl.Count -ne $requiredSl.Count) { throw 'El generador produjo un candidato incompleto o un formato nuevo que requiere revision.' }
    foreach ($key in $allowedMain) { if (-not $main.Contains($key)) { throw "Falta $key" } }
    foreach ($key in $requiredSl) { if (-not $sl.Contains($key)) { throw "Falta $key" } }
    foreach ($prefix in @('LocalOnly','SingleUser','DefPolicy')) {
        if ($main["$($prefix)Patch.x64"] -ne '1') { throw "$prefix debe estar habilitado en el candidato." }
        $codeName = $main["$($prefix)Code.x64"]
        if (-not $codes.Contains($codeName) -or $codes[$codeName] -notmatch '^(?:[0-9A-Fa-f]{2})+$') {
            throw "PatchCodes.$codeName no existe o no contiene bytes validos. No se inventara un codigo."
        }
    }
    if ($main['SLInitHook.x64'] -ne '1' -or $main['SLInitFunc.x64'] -ne 'New_CSLQuery_Initialize') { throw 'Hook SLInit no reconocido.' }
    foreach ($key in $allowedMain | Where-Object { $_ -like '*Offset.x64' }) {
        $value = $main[$key]
        if ($value -notmatch '^[0-9A-Fa-f]{1,8}$') { throw "Offset invalido: $key" }
        $address = [Convert]::ToUInt64($value,16)
        if ($address -eq 0 -or $address -ge $ImageSize) { throw "Offset fuera de la imagen: $key" }
    }
    foreach ($key in $requiredSl) {
        $value = $sl[$key]
        if ($value -notmatch '^[0-9A-Fa-f]{1,8}$') { throw "Direccion SLInit invalida: $key" }
        $address = [Convert]::ToUInt64($value,16)
        if ($address -eq 0 -or ($address + 4) -gt $ImageSize) { throw "Direccion SLInit fuera de la imagen: $key" }
    }
    foreach ($prefix in @('LocalOnly','SingleUser','DefPolicy')) {
        $address = [Convert]::ToUInt64($main["$($prefix)Offset.x64"],16)
        $byteCount = $codes[$main["$($prefix)Code.x64"]].Length / 2
        if (($address + $byteCount) -gt $ImageSize) { throw "El parche $prefix excede SizeOfImage." }
    }
    # Add only absent x64 keys; an existing x86 section can coexist. Conflicts fail closed.
    foreach ($sectionName in @($Version,"$Version-SLInit")) {
        $incoming = $candidate.Sections[$sectionName]
        if ($base.Sections.Contains($sectionName)) {
            $existing = $base.Sections[$sectionName]
            foreach ($key in $incoming.Values.Keys) {
                if ($existing.Values.Contains($key)) {
                    if ($existing.Values[$key] -cne $incoming.Values[$key]) { throw "Conflicto en [$sectionName] $key; se requiere revision." }
                } else { $existing.Values.Add($key,$incoming.Values[$key]); $existing.Lines.Add("$key=$($incoming.Values[$key])") }
            }
        } else { $base.Sections.Add($sectionName,$incoming) }
    }
    $lines = New-Object 'Collections.Generic.List[string]'
    foreach ($line in $base.Preamble) { $lines.Add($line) }
    foreach ($section in $base.Sections.Values) { foreach ($line in $section.Lines) { $lines.Add($line) }; $lines.Add('') }
    $merged = (($lines -join "`r`n").TrimEnd([char]13,[char]10)) + "`r`n`r`n"
    $null = ConvertFrom-RdpCandidateIni -Text $merged -Label 'INI combinado'
    return $merged
}

function Get-RdpGeneratorExecutable([string]$Directory) {
    $manifest = Get-Content -Raw -LiteralPath (Join-Path $Directory 'manifest.json') -ErrorAction Stop | ConvertFrom-Json
    if ($manifest.schema_version -ne 1 -or $manifest.mode -ne 'symbols-only' -or $manifest.upstream_commit -ne $script:RdpCandidateGeneratorCommit) { throw 'Manifiesto del generador no reconocido.' }
    $required = @('RDPWrapOffsetFinder.exe','dbghelp.dll','symsrv.dll','symsrv.yes')
    if (@($manifest.files).Count -ne $required.Count) { throw 'Lista de archivos del generador incompleta.' }
    $seen = @{}
    foreach ($item in $manifest.files) {
        if ($item.name -notin $required -or $seen.ContainsKey($item.name) -or $item.sha256 -notmatch '^[0-9A-Fa-f]{64}$') { throw 'Entrada del manifiesto del generador invalida.' }
        $seen[$item.name] = $true
        if ((Get-FileHash -LiteralPath (Join-Path $Directory $item.name) -Algorithm SHA256 -ErrorAction Stop).Hash -ne $item.sha256) { throw "Hash incorrecto del generador: $($item.name)" }
    }
    foreach ($dll in Get-ChildItem -LiteralPath $Directory -Filter '*.dll' -File) {
        if ($dll.Name -notin $required) { throw "DLL adicional no declarada junto al generador: $($dll.Name)" }
    }
    return (Join-Path $Directory 'RDPWrapOffsetFinder.exe')
}

function Invoke-RdpSymbolProcess {
    param([string]$Executable,[string]$DllPath,[string]$OutputDirectory,[int]$TimeoutSeconds=180)
    if ($DllPath.Contains('"') -or $DllPath.Length -ge 240) { throw 'Ruta de DLL no admitida por el generador.' }
    $info = New-Object Diagnostics.ProcessStartInfo
    $info.FileName = $Executable
    $info.Arguments = '"' + $DllPath + '"'
    $info.WorkingDirectory = $OutputDirectory
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.WindowStyle = [Diagnostics.ProcessWindowStyle]::Hidden
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.EnvironmentVariables['_NT_SYMBOL_PATH'] = 'srv*' + (Join-Path $OutputDirectory 'symbols') + '*https://msdl.microsoft.com/download/symbols'
    $info.EnvironmentVariables.Remove('_NT_ALT_SYMBOL_PATH')
    $process = New-Object Diagnostics.Process
    $process.StartInfo = $info
    try {
        if (-not $process.Start()) { throw 'No se pudo iniciar el generador.' }
        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit($TimeoutSeconds * 1000)) {
            $process.Kill()
            $process.WaitForExit()
            throw "La generacion excedio $TimeoutSeconds segundos; no se cambia el servicio."
        }
        $stdout = $stdoutTask.GetAwaiter().GetResult()
        $stderr = $stderrTask.GetAwaiter().GetResult()
        [IO.File]::WriteAllText((Join-Path $OutputDirectory 'generator-stdout.txt'), $stdout)
        [IO.File]::WriteAllText((Join-Path $OutputDirectory 'generator-stderr.txt'), $stderr)
        if ($process.ExitCode -ne 0) { throw "El generador fallo con codigo $($process.ExitCode). Consulta generator-stderr.txt; no se cambia el servicio." }
        return $stdout
    } finally { $process.Dispose() }
}

function Invoke-GenerateCandidate {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)][string]$TermsrvPath,
        [Parameter(Mandatory=$true)][string]$BaseIniPath,
        [Parameter(Mandatory=$true)][string]$OutputDirectory
    )
    $ErrorActionPreference = 'Stop'
    $output = (Resolve-Path -LiteralPath $OutputDirectory).Path
    $resultPath = Join-Path $output 'rdpwrap.generated.ini'
    if (Test-Path -LiteralPath $resultPath) { throw 'El candidato ya existe; se conserva sin sobrescribir.' }
    $dll = Get-RdpCandidateDllInfo -Path $TermsrvPath
    $generatorDir = Join-Path (Split-Path -Parent $script:RdpCandidateScriptDirectory) 'generator'
    $exe = Get-RdpGeneratorExecutable -Directory $generatorDir
    $snapshot = Join-Path $output 'termsrv.dll'
    if (Test-Path -LiteralPath $snapshot) { throw 'Ya existe una instantanea de DLL en la carpeta de salida.' }
    Copy-Item -LiteralPath $dll.Path -Destination $snapshot
    if ((Get-FileHash -LiteralPath $snapshot -Algorithm SHA256).Hash -ne $dll.Sha256) { throw 'La DLL cambio durante la copia; se cancela.' }
    $generated = Invoke-RdpSymbolProcess -Executable $exe -DllPath $snapshot -OutputDirectory $output
    if ((Get-FileHash -LiteralPath $dll.Path -Algorithm SHA256).Hash -ne $dll.Sha256) { throw 'Windows actualizo termsrv.dll durante el analisis; se cancela.' }
    $merged = Merge-RdpGeneratedCandidate -BaseText ([IO.File]::ReadAllText((Resolve-Path -LiteralPath $BaseIniPath).Path)) -GeneratedText $generated -Version $dll.Version -ImageSize $dll.ImageSize
    [IO.File]::WriteAllText($resultPath, $merged, [Text.UTF8Encoding]::new($false))
    $source = 'https://github.com/llccd/RDPWrapOffsetFinder/tree/' + $script:RdpCandidateGeneratorCommit
    $result = [pscustomobject]@{ IniPath=$resultPath; Version=$dll.Version; Architecture='x64'; Source=$source; Status='generated-unverified'; Tested=$false; TermsrvSha256=$dll.Sha256 }
    $result | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $output 'candidate.json') -Encoding UTF8
    return $result
}
