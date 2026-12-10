# Compilar este fork

Este repositorio conserva el instalador y la interfaz Delphi de
`sebaxakerhtc/rdpwrap`, y añade el núcleo C++ de Stas'M/Fusix con fuente fijada,
un catálogo propio y las herramientas de actualización. Las compilaciones no
instalan archivos ni ejecutan funciones de `TermService`.

## Núcleo C++ x86 y x64

Requisitos para la compilación de CI: Visual Studio 2022 Build Tools con
**Desktop development with C++**, MSVC v143, Windows SDK y Python 3.10 o posterior.

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\Build-Wrapper.ps1 -Architecture all -VerifyReproducible
```

El script detecta VS 2022 mediante `vswhere`, registra la versión exacta de las
herramientas y del SDK, compila ambas arquitecturas y verifica los encabezados PE
y los exports `ServiceMain` y `SvchostPushServiceGlobals` sin cargar la DLL.
Los resultados quedan en `build-out/wrapper/msvc/x86` y `x64`, con sus manifiestos
y licencias. Las estructuras FARJMP tienen assertions de tamaño al compilar.

`-VerifyReproducible` hace dos recompilaciones con MSVC `/Brepro` y exige el mismo
SHA-256. Esta comprobación solo declara igualdad para el mismo código y la misma
combinación de compilador/SDK; no implica igualdad entre distintas versiones del
compilador. Para repetir una compilación anterior, usa los valores registrados:

```powershell
.\scripts\Build-Wrapper.ps1 -VCToolsVersion <version-del-manifiesto> -WindowsSdkVersion <version-del-manifiesto> -VerifyReproducible
```

También existe una ruta portátil para comprobar la compilación sin instalar
Visual Studio:

```powershell
.\scripts\Build-Wrapper.ps1 -Toolchain Zig -ZigPath C:\herramientas\zig.exe
```

Se compilaron e inspeccionaron localmente las dos DLL con **Zig 0.13.0 / Clang**.
El ZIP oficial de esa herramienta tiene SHA-256
`d859994725ef9402381e557c60bb57497215682e355204d754ee3df75ee3c158`:
[descarga oficial](https://ziglang.org/download/0.13.0/zig-windows-x86_64-0.13.0.zip).
No se descarga ni se ejecuta un compilador automáticamente desde el script.
Esta ruta escribe en `build-out/wrapper/zig`; usa el runtime de Zig/MinGW y
conserva timestamps normales del enlazador, por lo que no acepta
`-VerifyReproducible`. Los binarios de distintas rutas no son equivalentes byte
por byte. Los manifiestos distinguen la herramienta usada.

La implementación compilada procede del núcleo C++ original; no se afirma que
contenga cambios del binario modificado de sebaxakerhtc que no se hayan portado.
Las modificaciones de portabilidad y seguridad y la revisión original están descritas en
[`src-wrapper/SOURCE.md`](src-wrapper/SOURCE.md). El actualizador no reemplaza
automáticamente la DLL instalada por estas compilaciones. **Todavía requieren
una prueba de inicio de sesión RDP y multisesión en un entorno de prueba.**

## Generador de offsets

```powershell
.\scripts\Build-OffsetFinder.ps1
```

Requiere CMake 3.21+, VS 2022 C++, Git y el componente **Debugging Tools for
Windows** del SDK, con `dbghelp.dll` y `symsrv.dll` x64. Se puede indicar otra
carpeta de ese componente con `-DebuggerDirectory`. No sustituirla por las DLL
de System32: su disponibilidad de símbolos puede ser diferente. Antes de
empaquetarlas, el script exige que ambas DLL tengan una firma Authenticode
`Valid` y que la organización del certificado firmante sea
`Microsoft Corporation`; la cadena de confianza debe ser verificable en el equipo de
compilación. El script no instala certificados ni carga esas DLL.

La fuente de OffsetFinder, Zydis y sus dependencias está fijada a revisiones
concretas. La compilación descarga esas fuentes, no ejecutables de terceros.
El paquete queda en `build-out/generator` con un manifiesto de hashes y las
licencias. Solo se incluye el generador asistido por símbolos; no se usa la
variante heurística sin símbolos como fallback automático.

La fuente del generador también se compiló localmente con la herramienta
portátil Zig como comprobación de compilación/enlace. Ese ejecutable de prueba
por sí solo no constituye un paquete listo: en el equipo de desarrollo no
estaba el par del SDK `dbghelp.dll`/`symsrv.dll`, y no se ejecutó una generación
real contra `termsrv.dll` en esa primera comprobación. La ruta MSVC y el paquete
completo con las DLL del SDK ya pasaron en
[GitHub Actions](https://github.com/kingjumper/rdpwrap/actions/runs/48468675620).
El estado de las pruebas funcionales está en [docs/VALIDATION.md](docs/VALIDATION.md).

Compilar el generador no demuestra que pueda encontrar todos los offsets de
una actualización futura. Si Microsoft aún no publica los símbolos o cambia
el patrón esperado, la generación debe fallar y conservar el INI instalado.

## Interfaz e instalador Delphi del mod

Los proyectos originales `src-RDP_CnC` y `src-installer` siguen presentes. Su
README original especifica **Embarcadero RAD Studio 11**. Los runners públicos de
GitHub no proporcionan ese compilador, por lo que el workflow no afirma haber
reconstruido estos ejecutables.

Desde una consola configurada con el `rsvars.bat` de RAD Studio:

```cmd
msbuild src-RDP_CnC\RDP_CnC.dproj /t:Build /p:Config=Release /p:Platform=Win32
msbuild src-installer\RDPWInst.dproj /t:Build /p:Config=Release /p:Platform=Win32
```

Los proyectos usan VCL, recursos y estilos de Delphi. Conservan `resource.res`
del upstream: recompilar `RDPWInst` no regenera por sí solo las DLL ni el INI
embebidos en esos recursos. Antes de distribuir un instalador gráfico hay que
reconstruir y verificar explícitamente esos recursos. `RDPW_Installer.exe` era
además un envoltorio generado con Bat to Exe Converter; no se anuncia aquí una
reproducción idéntica de ese archivo. Los scripts propios permiten mantener la
instalación existente sin depender de ese envoltorio.

## GitHub Actions

`Build source artifacts` compila ambas DLL con MSVC, exige reconstrucción
idéntica, compila OffsetFinder y prepara un artefacto con DLLs, generador,
catálogo, INI, scripts, manifiestos y licencias. No publica una release ni
instala nada en un servidor. El workflow falla si falta una dependencia de
compilación; no presenta un paquete incompleto como listo.

El workflow `Validate INI` comprueba los datos y simula la actualización y la
recuperación. Las pruebas simuladas y las inspecciones PE no sustituyen una
prueba real de acceso RDP.
