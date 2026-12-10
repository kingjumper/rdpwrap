# Read-only by default. -Apply prepares a local, version-bound update package.
# Compatible with Windows PowerShell 5.1. Remote requests download DATA only.
[CmdletBinding()]
param(
    [switch]$Apply,
    [switch]$GenerateMissing,
    [string]$SourceRoot,
    [ValidatePattern('^[A-Za-z0-9][A-Za-z0-9-]{0,38}/[A-Za-z0-9][A-Za-z0-9._-]{0,99}$')]
    [string]$Repository = 'kingjumper/rdpwrap',
    [ValidateNotNullOrEmpty()][string]$Branch = 'MOD'
)
$ErrorActionPreference = 'Stop'
$script:RdpUpdaterDirectory = $PSScriptRoot

function Get-RdpSha256([byte[]]$Bytes) {
    $hasher = [Security.Cryptography.SHA256]::Create()
    try { return [BitConverter]::ToString($hasher.ComputeHash($Bytes)).Replace('-','') }
    finally { $hasher.Dispose() }
}

function ConvertTo-RdpLegacyIniBytes([byte[]]$Bytes) {
    # Normalize only AFTER authenticating the source bytes. Older wrappers require CRLF.
    $utf8 = New-Object Text.UTF8Encoding($false,$true)
    $text = $utf8.GetString($Bytes).TrimStart([char]0xFEFF)
    $text = $text.Replace("`r`n","`n").Replace("`r","`n").Replace("`n","`r`n")
    return ,$utf8.GetBytes($text)
}

function Get-RdpPeMachine([string]$Path) {
    $reader = New-Object IO.BinaryReader([IO.File]::OpenRead($Path))
    try {
        if ($reader.BaseStream.Length -lt 64 -or $reader.ReadUInt16() -ne 0x5A4D) { throw 'Cabecera MZ invalida.' }
        $reader.BaseStream.Position = 0x3C
        $offset = $reader.ReadUInt32()
        if ($offset -gt ($reader.BaseStream.Length - 6)) { throw 'Cabecera PE fuera del archivo.' }
        $reader.BaseStream.Position = $offset
        if ($reader.ReadUInt32() -ne 0x00004550) { throw 'Firma PE invalida.' }
        return $reader.ReadUInt16()
    } finally { $reader.Dispose() }
}

function ConvertTo-RdpDetection($WindowsInfo, $FileInfo, [uint16]$Machine) {
    $architecture = switch ($Machine) {
        0x8664 { 'x64' }
        0x014C { 'x86' }
        0xAA64 { 'ARM64' }
        default { 'unsupported-0x{0:X4}' -f $Machine }
    }
    $version = '{0}.{1}.{2}.{3}' -f $FileInfo.FileMajorPart,$FileInfo.FileMinorPart,$FileInfo.FileBuildPart,$FileInfo.FilePrivatePart
    if ($version -notmatch '^\d+\.\d+\.\d+\.\d+$') { throw 'La DLL no contiene una version numerica valida.' }
    $build = [string]$WindowsInfo.CurrentBuildNumber
    if (-not $build) { $build = [string]$WindowsInfo.CurrentBuild }
    return [pscustomobject]@{
        WindowsBuild = $build
        WindowsUBR = $WindowsInfo.UBR
        TermsrvVersion = $version
        Architecture = $architecture
    }
}

function Get-RdpDetectedSystem {
    $systemFolder = 'System32'
    if ([Environment]::Is64BitOperatingSystem -and -not [Environment]::Is64BitProcess) { $systemFolder = 'Sysnative' }
    $dll = Join-Path $env:SystemRoot ($systemFolder + '\termsrv.dll')
    $windows = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
    $version = (Get-Item -LiteralPath $dll).VersionInfo
    $detection = ConvertTo-RdpDetection -WindowsInfo $windows -FileInfo $version -Machine (Get-RdpPeMachine $dll)
    $detection | Add-Member -NotePropertyName TermsrvPath -NotePropertyValue $dll
    $detection | Add-Member -NotePropertyName TermsrvSha256 -NotePropertyValue ((Get-FileHash -LiteralPath $dll -Algorithm SHA256).Hash)
    return $detection
}

function Get-RdpGithubBytes([Uri]$Uri) {
    if ($Uri.Scheme -ne 'https' -or $Uri.Host -notin @('api.github.com','raw.githubusercontent.com') -or $Uri.UserInfo) {
        throw 'Solo se permiten URLs HTTPS de GitHub para los datos de actualizacion.'
    }
    $previousTls = [Net.ServicePointManager]::SecurityProtocol
    [Net.ServicePointManager]::SecurityProtocol = $previousTls -bor [Net.SecurityProtocolType]::Tls12
    $response = $null
    $stream = $null
    $memory = New-Object IO.MemoryStream
    try {
        $request = [Net.HttpWebRequest]::Create($Uri)
        $request.Method = 'GET'
        $request.UserAgent = 'kingjumper-rdpwrap-updater/1'
        $request.Accept = 'application/vnd.github+json'
        $request.AllowAutoRedirect = $false
        $request.Timeout = 15000
        $request.ReadWriteTimeout = 15000
        $response = $request.GetResponse()
        if ([int]$response.StatusCode -ne 200) { throw "GitHub devolvio HTTP $([int]$response.StatusCode)." }
        $stream = $response.GetResponseStream()
        $buffer = New-Object byte[] 65536
        while (($count = $stream.Read($buffer,0,$buffer.Length)) -gt 0) {
            if ($memory.Length + $count -gt 16777216) { throw 'La respuesta excede el limite de 16 MiB.' }
            $memory.Write($buffer,0,$count)
        }
        return ,$memory.ToArray()
    } finally {
        if ($null -ne $stream) { $stream.Dispose() }
        if ($null -ne $response) { $response.Dispose() }
        $memory.Dispose()
        [Net.ServicePointManager]::SecurityProtocol = $previousTls
    }
}

function ConvertFrom-RdpJsonBytes([byte[]]$Bytes) {
    return ([Text.Encoding]::UTF8.GetString($Bytes).TrimStart([char]0xFEFF) | ConvertFrom-Json)
}

function Get-RdpUpdateData([string]$LocalRoot, [string]$Repo, [string]$Ref) {
    if ($LocalRoot) {
        $resolved = (Resolve-Path -LiteralPath $LocalRoot).ProviderPath
        if (-not [IO.Directory]::Exists($resolved)) { throw 'SourceRoot debe ser una carpeta local existente.' }
        $catalogBytes = [IO.File]::ReadAllBytes((Join-Path $resolved 'catalog.json'))
        $iniBytes = [IO.File]::ReadAllBytes((Join-Path $resolved 'rdpwrap.ini'))
        return [pscustomobject]@{
            Catalog = (ConvertFrom-RdpJsonBytes $catalogBytes)
            IniBytes = $iniBytes
            Origin = $resolved
            Commit = $null
        }
    }
    if ($Repo -notmatch '^[A-Za-z0-9][A-Za-z0-9-]{0,38}/[A-Za-z0-9][A-Za-z0-9._-]{0,99}$') { throw 'Repositorio invalido; usa propietario/nombre.' }
    if ([string]::IsNullOrWhiteSpace($Ref)) { throw 'La rama no puede estar vacia.' }
    $encodedRef = [Uri]::EscapeDataString($Ref)
    $commitData = ConvertFrom-RdpJsonBytes (Get-RdpGithubBytes ([Uri]("https://api.github.com/repos/$Repo/commits/$encodedRef")))
    $commit = [string]$commitData.sha
    if ($commit -notmatch '^[0-9a-fA-F]{40}$') { throw 'GitHub no devolvio un commit SHA valido.' }
    $base = "https://raw.githubusercontent.com/$Repo/$commit"
    $catalog = ConvertFrom-RdpJsonBytes (Get-RdpGithubBytes ([Uri]("$base/catalog.json")))
    $iniBytes = Get-RdpGithubBytes ([Uri]("$base/rdpwrap.ini"))
    return [pscustomobject]@{ Catalog=$catalog; IniBytes=$iniBytes; Origin=$base; Commit=$commit }
}

function Assert-RdpCatalogEnvelope($Catalog) {
    if ($Catalog.schema_version -ne 1 -or $Catalog.ini_file -cne 'rdpwrap.ini' -or $Catalog.ini_sha256 -notmatch '^[0-9a-fA-F]{64}$') {
        throw 'El catalogo no tiene el formato o hash esperado.'
    }
}

function Assert-RdpIniSafety([byte[]]$Bytes) {
    # An INI controls privileged memory patches: the hash is not a substitute for bounds checks.
    $utf8 = New-Object Text.UTF8Encoding($false,$true)
    $text = $utf8.GetString($Bytes).TrimStart([char]0xFEFF)
    if ($text -match '[\x00-\x08\x0B\x0C\x0E-\x1F]') { throw 'El INI contiene bytes de control no permitidos.' }
    $sections = @{}
    $current = $null
    foreach ($line in (($text -replace "`r`n", "`n" -replace "`r", "`n") -split "`n")) {
        if ($utf8.GetByteCount($line) -gt 510) { throw 'El INI contiene una linea demasiado larga para el parser Wrapper.' }
        $clean = $line.Trim([char]32,[char]9)
        if (-not $clean) { continue }
        # Legacy binaries recognize comments only when ';' is the first physical byte.
        if ($clean.StartsWith(';') -or $clean.StartsWith('#')) {
            if (-not $line.StartsWith(';')) { throw 'El INI contiene un comentario ambiguo para el parser Wrapper heredado.' }
            continue
        }
        if ($clean -match '^\[([^\]]+)\]$') {
            if ($clean -cne $line) { throw 'Los encabezados INI no pueden tener espacios exteriores con el parser Wrapper heredado.' }
            $name = $Matches[1]
            if ($utf8.GetByteCount($name) -gt 254 -or $sections.ContainsKey($name)) { throw 'El INI contiene una seccion demasiado larga o duplicada.' }
            $current = $name
            $sections[$name] = @{}
            continue
        }
        $equal = $line.IndexOf('=')
        if ($null -eq $current -or $equal -lt 1) { throw 'El INI contiene una linea fuera de una seccion o sin clave=valor.' }
        $rawName = $line.Substring(0,$equal)
        $rawValue = $line.Substring($equal+1)
        $name = $rawName.Trim([char]32,[char]9)
        $value = $rawValue.Trim([char]32,[char]9)
        # The inherited C++ parser copies raw fields before trimming, including two trailing bytes.
        if (-not $name -or $utf8.GetByteCount($rawName) -gt 254 -or $utf8.GetByteCount($rawValue) -gt 253) {
            throw 'El INI contiene un nombre o valor demasiado largo para el parser Wrapper.'
        }
        if ($sections[$current].ContainsKey($name)) { throw 'El INI contiene una clave duplicada.' }
        $sections[$current][$name] = $value
        if ($current -ieq 'Main' -and $name -ieq 'LogFile' -and $value -notin @('rdpwrap.txt','\rdpwrap.txt')) {
            throw 'LogFile solo permite rdpwrap.txt o \rdpwrap.txt. Se rechazan rutas remotas, device y destinos arbitrarios.'
        }
    }
    if (-not $sections.ContainsKey('Main') -or -not $sections.ContainsKey('PatchCodes')) { throw 'El INI debe incluir Main y PatchCodes.' }
}

function Select-RdpCatalogEntry($Catalog, $Detection) {
    if ($Detection.Architecture -cne 'x64') { throw "Arquitectura $($Detection.Architecture) no soportada por este actualizador; solo x64. No se modificara el servicio." }
    Assert-RdpCatalogEnvelope $Catalog
    $matches = @($Catalog.entries | Where-Object { $_.version -ceq $Detection.TermsrvVersion -and $_.architecture -ceq $Detection.Architecture })
    if ($matches.Count -eq 0) { throw "No existe soporte exacto en el catalogo para $($Detection.TermsrvVersion) $($Detection.Architecture). No se modificara el servicio." }
    if ($matches.Count -ne 1) { throw 'El catalogo contiene entradas duplicadas para esta version y arquitectura.' }
    $entry = $matches[0]
    if ($entry.status -notin @('candidate','upstream-unverified','generated-unverified','tested') -or $entry.tested -isnot [bool]) { throw 'Estado de pruebas invalido en el catalogo.' }
    if (($entry.status -eq 'tested') -ne $entry.tested) { throw 'El estado y la marca tested no coinciden.' }
    if ($entry.source -isnot [string] -or $entry.source -notmatch '^https://') { throw 'La entrada no indica una fuente HTTPS.' }
    return $entry
}

function Assert-RdpUpdateData($Data, $Detection) {
    Assert-RdpCatalogEnvelope $Data.Catalog
    $hash = Get-RdpSha256 -Bytes $Data.IniBytes
    if ($hash -ne $Data.Catalog.ini_sha256) { throw 'El SHA-256 del INI no coincide con el catalogo. No se modificara el servicio.' }
    Assert-RdpIniSafety -Bytes $Data.IniBytes
    $entry = Select-RdpCatalogEntry -Catalog $Data.Catalog -Detection $Detection
    $text = [Text.Encoding]::UTF8.GetString($Data.IniBytes)
    $pattern = '(?ms)^\[' + [regex]::Escape($Detection.TermsrvVersion) + '\]\s*\r?\n(.*?)(?=^\[|\z)'
    $sections = [regex]::Matches($text,$pattern)
    if ($sections.Count -ne 1 -or $sections[0].Groups[1].Value -notmatch '(?m)^\s*\w+\.x64\s*=') {
        throw 'La entrada declarada no aparece una sola vez con claves x64 en el INI.'
    }
    return $entry
}

function Assert-RdpAdministrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw 'Ejecuta ACTUALIZAR-AUTOMATICAMENTE.cmd como administrador.' }
    if (-not [Environment]::Is64BitProcess) { throw 'La aplicacion requiere PowerShell de 64 bits. Usa el lanzador CMD incluido.' }
}

function New-RdpProtectedDirectory([string]$Prefix) {
    $folder = Join-Path $env:ProgramData ($Prefix + [Guid]::NewGuid().ToString('N'))
    $acl = New-Object Security.AccessControl.DirectorySecurity
    $acl.SetAccessRuleProtection($true,$false)
    foreach ($sid in @('S-1-5-18','S-1-5-32-544')) {
        $account = New-Object Security.Principal.SecurityIdentifier($sid)
        $rule = New-Object Security.AccessControl.FileSystemAccessRule($account,'FullControl','ContainerInherit,ObjectInherit','None','Allow')
        $acl.AddAccessRule($rule)
    }
    [IO.Directory]::CreateDirectory($folder,$acl) | Out-Null
    return $folder
}

function Invoke-RdpGenerateMissing($Data, $Detection) {
    $helper = Join-Path $script:RdpUpdaterDirectory 'Generate-Candidate.ps1'
    if (-not (Test-Path -LiteralPath $helper -PathType Leaf)) { throw 'No se encontro el generador local de candidatos. No se modificara el servicio.' }
    if ($Detection.TermsrvSha256 -notmatch '^[0-9a-fA-F]{64}$' -or -not (Test-Path -LiteralPath $Detection.TermsrvPath -PathType Leaf)) {
        throw 'Falta la identidad exacta de la DLL para generar offsets.'
    }
    if ((Get-FileHash -LiteralPath $Detection.TermsrvPath -Algorithm SHA256).Hash -ne $Detection.TermsrvSha256) {
        throw 'termsrv.dll cambio despues de la deteccion. Vuelve a comprobar antes de generar.'
    }
    $folder = New-RdpProtectedDirectory -Prefix 'RDPWrapper-Generated-'
    $baseIni = Join-Path $folder 'rdpwrap.base.ini'
    [IO.File]::WriteAllBytes($baseIni,$Data.IniBytes)
    . $helper
    $generated = Invoke-GenerateCandidate -TermsrvPath $Detection.TermsrvPath -BaseIniPath $baseIni -OutputDirectory $folder
    if ($generated.Version -cne $Detection.TermsrvVersion -or $generated.Architecture -cne 'x64' -or $generated.Status -cne 'generated-unverified' -or $generated.Tested -isnot [bool] -or $generated.Tested -ne $false) {
        throw 'El generador no devolvio un candidato coherente con la DLL detectada.'
    }
    if ($generated.TermsrvSha256 -ne $Detection.TermsrvSha256 -or (Get-FileHash -LiteralPath $Detection.TermsrvPath -Algorithm SHA256).Hash -ne $Detection.TermsrvSha256) {
        throw 'La DLL utilizada por el generador no coincide con la DLL actual. No se modificara el servicio.'
    }
    $generatedPath = [IO.Path]::GetFullPath([string]$generated.IniPath)
    if (-not $generatedPath.StartsWith($folder.TrimEnd('\') + '\',[StringComparison]::OrdinalIgnoreCase)) { throw 'El generador devolvio un archivo fuera de su carpeta de trabajo.' }
    $bytes = [IO.File]::ReadAllBytes($generatedPath)
    $entry = [pscustomobject]@{
        version=$Detection.TermsrvVersion; architecture='x64'; status='generated-unverified'
        tested=$false; source=$generated.Source
    }
    $catalog = [pscustomobject]@{schema_version=1;ini_file='rdpwrap.ini';ini_sha256=(Get-RdpSha256 $bytes);entries=@($entry)}
    return [pscustomobject]@{Catalog=$catalog;IniBytes=$bytes;Origin=$folder;Commit=$Data.Commit}
}

function Invoke-RdpPreparedUpdate($Data, $Detection, $Entry) {
    # The executable template comes only from this LOCAL installation, never from the network.
    $templatePath = Join-Path $script:RdpUpdaterDirectory 'Actualizar-RDPWrapper.template.ps1'
    $template = [IO.File]::ReadAllText($templatePath)
    if ([regex]::Matches($template,'__TERMSRV_VERSION__').Count -ne 1 -or [regex]::Matches($template,'__INI_SHA256__').Count -ne 1 -or [regex]::Matches($template,'__TERMSRV_SHA256__').Count -ne 1) {
        throw 'La plantilla local del actualizador no tiene el formato esperado.'
    }
    if ($Detection.TermsrvSha256 -notmatch '^[0-9a-fA-F]{64}$') { throw 'Falta el hash de la DLL detectada.' }
    # Recheck source identity before conversion, then bind the worker to the delivered bytes.
    $sourceHash = Get-RdpSha256 -Bytes $Data.IniBytes
    if ($sourceHash -ne $Data.Catalog.ini_sha256) { throw 'El INI cambio antes de preparar el paquete.' }
    Assert-RdpIniSafety -Bytes $Data.IniBytes
    $deliveredBytes = ConvertTo-RdpLegacyIniBytes -Bytes $Data.IniBytes
    $hash = Get-RdpSha256 -Bytes $deliveredBytes
    $workerText = $template.Replace('__TERMSRV_VERSION__',$Detection.TermsrvVersion).Replace('__INI_SHA256__',$hash).Replace('__TERMSRV_SHA256__',$Detection.TermsrvSha256)
    $tokens = $null
    $errors = $null
    [Management.Automation.Language.Parser]::ParseInput($workerText,[ref]$tokens,[ref]$errors) | Out-Null
    if ($errors.Count) { throw 'La plantilla local no supera la comprobacion de sintaxis.' }
    $folder = New-RdpProtectedDirectory -Prefix 'RDPWrapper-AutoPackage-'
    [IO.File]::WriteAllBytes((Join-Path $folder 'rdpwrap.ini'),$deliveredBytes)
    $worker = Join-Path $folder 'Actualizar-RDPWrapper.ps1'
    [IO.File]::WriteAllText($worker,$workerText,[Text.UTF8Encoding]::new($false))
    @{
        termsrv_version=$Detection.TermsrvVersion; architecture=$Detection.Architecture
        ini_sha256=$hash; source_ini_sha256=$sourceHash; status=$Entry.status; tested=$Entry.tested
        source=$Entry.source; origin=$Data.Origin; commit=$Data.Commit; termsrv_sha256=$Detection.TermsrvSha256
    } | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $folder 'package.json') -Encoding UTF8
    $powershell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    & $powershell -NoProfile -ExecutionPolicy Bypass -File $worker -Mode Prepare
    if ($LASTEXITCODE -ne 0) { throw "No se completo la preparacion del cambio. Revisa $folder" }
}

function Invoke-RdpAutoUpdate([switch]$DoApply, [switch]$DoGenerateMissing, [string]$LocalRoot, [string]$Repo, [string]$Ref) {
    $detection = Get-RdpDetectedSystem
    Write-Host "Windows: $($detection.WindowsBuild).$($detection.WindowsUBR)"
    Write-Host "termsrv.dll: $($detection.TermsrvVersion) ($($detection.Architecture))"
    if ($detection.Architecture -cne 'x64') { throw "Arquitectura $($detection.Architecture) no soportada; solo x64. No se modificara el servicio." }
    if ($DoApply) { Assert-RdpAdministrator }
    $data = Get-RdpUpdateData -LocalRoot $LocalRoot -Repo $Repo -Ref $Ref
    # Validate the baseline bytes even when the requested version is absent.
    Assert-RdpCatalogEnvelope $data.Catalog
    if ((Get-RdpSha256 $data.IniBytes) -ne $data.Catalog.ini_sha256) { throw 'El SHA-256 del INI no coincide con el catalogo. No se modificara el servicio.' }
    Assert-RdpIniSafety -Bytes $data.IniBytes
    $matches = @($data.Catalog.entries | Where-Object { $_.version -ceq $detection.TermsrvVersion -and $_.architecture -ceq $detection.Architecture })
    if ($matches.Count -eq 0 -and $DoApply -and $DoGenerateMissing) {
        Write-Host 'No hay entrada exacta. Se intentara generar un candidato usando simbolos para esta DLL.'
        $data = Invoke-RdpGenerateMissing -Data $data -Detection $detection
    }
    $entry = Assert-RdpUpdateData -Data $data -Detection $detection
    Write-Host "Configuracion encontrada: $($entry.status). Prueba real registrada: $($entry.tested)."
    if (-not $entry.tested) { Write-Host 'Esta entrada aun requiere comprobar una conexion RDP real y las sesiones necesarias.' }
    Write-Host "Fuente del INI: $($data.Origin)"
    if ($DoApply) {
        Invoke-RdpPreparedUpdate -Data $data -Detection $detection -Entry $entry
    } else {
        Write-Host 'Solo comprobacion: no se modificaron archivos, servicios ni tareas. Usa -Apply para aplicar.'
    }
    return [pscustomobject]@{ Version=$detection.TermsrvVersion; Architecture=$detection.Architecture; Status=$entry.status; Commit=$data.Commit; ApplyRequested=[bool]$DoApply }
}

# Dot-sourcing loads helpers without detection, network requests, or service changes.
if ($MyInvocation.InvocationName -ne '.') {
    try { Invoke-RdpAutoUpdate -DoApply:$Apply -DoGenerateMissing:$GenerateMissing -LocalRoot $SourceRoot -Repo $Repository -Ref $Branch }
    catch { Write-Error $_; exit 1 }
}
