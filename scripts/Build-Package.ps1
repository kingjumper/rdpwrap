# Build only: does not install, register tasks, or restart any service.
[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][ValidatePattern('^\d+\.\d+\.\d+\.\d+$')][string]$TermsrvVersion,
    [ValidateSet('x64')][string]$Architecture = 'x64'
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'Update-RDPWrapper.ps1')
& python (Join-Path $root 'tools\build_ini.py') --check
if ($LASTEXITCODE -ne 0) { throw 'El INI no supera la validacion reproducible. No se genero un paquete.' }
$iniPath = Join-Path $root 'rdpwrap.ini'
$ini = [IO.File]::ReadAllText($iniPath)
$sectionPattern = '(?ms)^\[' + [regex]::Escape($TermsrvVersion) + '\]\s*\r?\n(.*?)(?=^\[|\z)'
$section = [regex]::Match($ini, $sectionPattern)
if (-not $section.Success -or $section.Groups[1].Value -notmatch '(?m)^\s*\w+\.x64\s*=') {
    throw "No se encontro soporte x64 para $TermsrvVersion en rdpwrap.ini."
}
$sourceBytes = [IO.File]::ReadAllBytes($iniPath)
$catalog = [IO.File]::ReadAllText((Join-Path $root 'catalog.json')) | ConvertFrom-Json
Assert-RdpCatalogEnvelope $catalog
$sourceHash = Get-RdpSha256 -Bytes $sourceBytes
if ($sourceHash -ne $catalog.ini_sha256) { throw 'El INI no coincide con el hash del catalogo.' }
Assert-RdpIniSafety -Bytes $sourceBytes
$deliveredBytes = ConvertTo-RdpLegacyIniBytes -Bytes $sourceBytes
$hash = Get-RdpSha256 -Bytes $deliveredBytes
$prefix = "RDPWrapper-$TermsrvVersion-$Architecture-" + $hash.Substring(0,12)
$dist = Join-Path $root 'dist'
$folder = Join-Path $dist $prefix
$zip = Join-Path $dist ($prefix + '.zip')
if ((Test-Path -LiteralPath $folder) -or (Test-Path -LiteralPath $zip)) {
    throw "El paquete ya existe: $folder. Se conserva; usa esa copia o mueve el resultado anterior."
}
[IO.Directory]::CreateDirectory($folder) | Out-Null
$template = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'Actualizar-RDPWrapper.template.ps1'))
$scriptText = $template.Replace('__TERMSRV_VERSION__', $TermsrvVersion).Replace('__INI_SHA256__', $hash).Replace('__TERMSRV_SHA256__', '')
$worker = Join-Path $folder 'Actualizar-RDPWrapper.ps1'
[IO.File]::WriteAllText($worker, $scriptText, [Text.UTF8Encoding]::new($false))
[IO.File]::WriteAllBytes((Join-Path $folder 'rdpwrap.ini'), $deliveredBytes)
Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'EJECUTAR-COMO-ADMIN.cmd') -Destination $folder
$metadataPath = Join-Path $root ("patches\$TermsrvVersion-$Architecture.json")
$status = 'upstream-unverified'
$tested = $false
$source = 'https://github.com/sebaxakerhtc/rdpwrap.ini'
if (Test-Path -LiteralPath $metadataPath) {
    $metadata = Get-Content -Raw -LiteralPath $metadataPath | ConvertFrom-Json
    if ($metadata.version -ne $TermsrvVersion -or $metadata.architecture -ne $Architecture) { throw 'Metadatos inconsistentes.' }
    if ($metadata.tested -isnot [bool]) { throw 'El estado tested debe ser booleano.' }
    $status = $metadata.status
    $tested = [bool]$metadata.tested
    $source = $metadata.source
}
@{
    termsrv_version = $TermsrvVersion; architecture = $Architecture; ini_sha256 = $hash; source_ini_sha256 = $sourceHash
    status = $status; tested = $tested; source = $source
    built_utc = [DateTime]::UtcNow.ToString('o')
} | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $folder 'package.json') -Encoding UTF8
$instructions = @"
RDP WRAPPER: $TermsrvVersion $Architecture
Estado de la configuracion: $status. Prueba real registrada: $tested.

Extrae todos los archivos en el servidor. Haz clic derecho sobre
EJECUTAR-COMO-ADMIN.cmd y elige Ejecutar como administrador.

El script comprueba la DLL exacta y el INI, guarda respaldo, y programa el
cambio como SYSTEM dentro de unos 30 segundos. RDP se desconectara.
Intenta reconectar despues de 1-2 minutos. Si falla, espera hasta 8 minutos:
hay restauracion ante errores y una comprobacion adicional a los 5 minutos.

Registro y respaldo: C:\ProgramData\RDPWrapper-AutoFix-<identificador>\
El destino se detecta desde TermService; incluye C:\Program Files\RDP Wrapper.
El script no modifica termsrv.dll, no descarga ejecutables y no reinicia Windows.
La prueba de servicio y puerto no garantiza un inicio de sesion o multisesion.
Al reconectar comprueba RDPConf y realiza una conexion RDP real.

Los paquetes candidate/upstream-unverified no tienen una prueba real registrada.
Restaurar el archivo anterior recupera el estado previo, no garantiza arreglarlo.
Origen: $source
"@
[IO.File]::WriteAllText((Join-Path $folder 'LEEME.txt'), $instructions, [Text.UTF8Encoding]::new($false))
$parseTokens = $null
$parseErrors = $null
[Management.Automation.Language.Parser]::ParseFile($worker, [ref]$parseTokens, [ref]$parseErrors) | Out-Null
if ($parseErrors.Count) { throw ($parseErrors | Out-String) }
$files = @('Actualizar-RDPWrapper.ps1','EJECUTAR-COMO-ADMIN.cmd','rdpwrap.ini','package.json','LEEME.txt') | ForEach-Object { Join-Path $folder $_ }
Compress-Archive -LiteralPath $files -DestinationPath $zip -CompressionLevel Optimal
Write-Output "Paquete: $zip"
Write-Output "Carpeta para pruebas simuladas: $folder"
