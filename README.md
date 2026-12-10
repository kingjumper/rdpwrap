# RDP Wrapper: fork de kingjumper

Fork de `sebaxakerhtc/rdpwrap` con fuentes de la DLL original, compilaciones de Windows y un actualizador que detecta la version real de `termsrv.dll`. Conserva las fuentes Delphi de la interfaz e instalador de Sebaxakerhtc y sus creditos.

El objetivo es mantener una instalacion existente despues de Windows Update: elegir una configuracion exacta o, si falta, intentar generar un candidato con simbolos de Microsoft. El cambio del INI se ejecuta como SYSTEM con respaldo y recuperacion, aunque se desconecte la sesion RDP.

## Actualizacion automatica

Extrae el paquete completo y ejecuta **`scripts/ACTUALIZAR-AUTOMATICAMENTE.cmd` como administrador**. El actualizador:

1. Lee la compilacion de Windows y los cuatro componentes numericos, arquitectura PE y SHA-256 de `termsrv.dll`.
2. Consulta el catalogo de este fork, fijando la descarga a un commit y comprobando el hash del INI.
3. Selecciona la entrada exacta. Si no existe, intenta generarla con el generador local y simbolos de Microsoft. No usa el modo sin simbolos.
4. Rechaza errores, resultados incompletos o incompatibles antes de detener el servicio.
5. Programa el respaldo, cambio y arranque de `TermService` fuera de la sesion RDP, con recuperacion adicional a los cinco minutos.

El cambio comienza aproximadamente 30 segundos despues del mensaje LISTO. Las conexiones RDP se interrumpen temporalmente. Intenta reconectar tras 1-2 minutos; si hubo un fallo, la recuperacion puede tardar hasta unos 8 minutos.

La ubicacion instalada se obtiene del registro y admite `C:\Program Files\RDP Wrapper`. Esta automatizacion admite DLL **AMD64/x64**. Las compilaciones de DLL x86 se ofrecen por separado; el actualizador no aplica offsets x64 en x86 o ARM64.

El `rdpwrap.ini` publicado usa UTF-8 sin BOM y saltos CRLF para las DLL Wrapper
heredadas. Conserva esos bytes al copiarlo: un INI con LF puede mostrar
`Fully supported` en RDPConf aunque el parser de la DLL no cargue los parches.
Ese indicador reconoce la seccion de version; no comprueba los parches en memoria
ni las sesiones simultaneas.

Para una comprobacion sin cambios:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts/Update-RDPWrapper.ps1
```

Para usar el catalogo y el INI del paquete local, sin consultar GitHub:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts/Update-RDPWrapper.ps1 -SourceRoot .
```

Agrega `-Apply -GenerateMissing` cuando quieras aplicar el cambio y permitir la generacion si falta soporte. Generar offsets sigue necesitando acceso a los simbolos de Microsoft y el directorio `generator/` del artefacto completo.

## Despues de futuras actualizaciones de Windows

Ejecuta una vez **`scripts/ACTIVAR-MANTENIMIENTO.cmd` como administrador** para instalar la comprobacion al arrancar Windows. Hace una comprobacion inicial y luego se ejecuta como SYSTEM dos minutos despues de cada arranque.

Si el INI instalado ya contiene la version exacta, usa UTF-8 sin BOM con CRLF y el servicio escucha, no reinicia RDP. Si encuentra LF, saltos mezclados o BOM, solicita la actualizacion segura aunque aparezca `Fully supported`. El mismo flujo de seleccion/generacion y recuperacion se usa si falta soporte o disponibilidad basica. Dos reintentos separados por cinco minutos cubren fallos transitorios, como falta de red al arrancar.

La tarea es `RDPWrapper-AutoMaintenance`. Su configuracion y registro quedan en `C:\ProgramData\RDPWrapper-Maintenance-<identificador>\`. Para desactivarla:

```powershell
Disable-ScheduledTask -TaskName RDPWrapper-AutoMaintenance
```

Descargar el repositorio no activa esta tarea; la instala el lanzador indicado. El mantenimiento actualiza configuracion, no reemplaza automaticamente las DLL instaladas.

La tarea utiliza una copia local de los scripts en ProgramData. Publicar cambios
en este repositorio no actualiza esa copia: las instalaciones anteriores necesitan
actualizar sus scripts para incorporar nuevas comprobaciones de mantenimiento.

## Que significa generar un candidato

La generacion local analiza la DLL concreta y sus simbolos; no consiste en renombrar la entrada de una version anterior. El generador y sus dependencias se verifican contra el manifiesto del paquete. El trabajador tambien verifica que la DLL no haya cambiado entre el analisis y la aplicacion.

Una salida valida estructuralmente no prueba autenticacion ni varias sesiones simultaneas. Los estados `candidate` y `generated-unverified` lo reflejan. El servicio y el puerto se comprueban, y ante fallos se intenta restaurar el INI anterior. Restaurar el estado anterior no garantiza corregir el fallo que ya existia.

Si Microsoft no publica simbolos suficientes o cambia la implementacion de forma incompatible con el generador, el intento se detiene y conserva el diagnostico. No se garantiza compatibilidad con todas las futuras builds. Consulta [el flujo de generacion](docs/AUTO-GENERATION.md).

Las entradas propias siguen marcadas como candidatas hasta registrar una prueba real:

- `10.0.19041.7940 x64`: [aporte comunitario](https://github.com/stascorp/rdpwrap/issues/4584#issuecomment-7544242892).
- `10.0.20348.6016 x64` (Windows Server 2022): [aporte de TheCodingCarson](https://github.com/stascorp/rdpwrap/issues/4585#issuecomment-7554783087). El catalogo permite seleccionarla directamente, sin generar offsets cuando la version de la DLL coincide.

## Desarrollo y compilaciones

Ve a [BUILDING.md](BUILDING.md) para compilar las DLL y distinguir la implementacion C++ original de los binarios de Sebaxakerhtc. Las fuentes Delphi de la interfaz e instalador requieren RAD Studio; conservar esas fuentes no significa que hayan sido recompiladas con el flujo C++.

Las herramientas de mantenimiento requieren Python 3.11 o posterior. El servidor solo necesita Windows PowerShell 5.1 de 64 bits y las dependencias del paquete.

```powershell
python tools/build_ini.py
python tools/build_catalog.py
python tools/build_ini.py --check
python tools/build_catalog.py --check
python -m unittest discover -s tests -v
```

`upstream/rdpwrap.ini` y `upstream.json` fijan la base. `patches/` conserva las correcciones propias y su procedencia. `rdpwrap.ini` y `catalog.json` son resultados generados. La combinacion rechaza conflictos de valores y referencias de PatchCodes inexistentes.

Para buscar cambios upstream sin adoptarlos ni instalarlos:

```powershell
python tools/sync_upstream.py
```

El candidato queda en `upstream/candidates/<commit>/` con un informe. Revisa las diferencias; para adoptarlo copia explicitamente su `rdpwrap.ini` a `upstream/rdpwrap.ini` y su `upstream.json` a la raiz, vuelve a generar INI/catalogo y ejecuta las pruebas. No adoptes un candidato cuyo informe indica conflictos.

Las comprobaciones estrictas de direcciones y arquitectura se aplican a los parches propios. La base heredada mantiene sus entradas historicas, incluido un error tipografico conocido en `10.0.27902.1000-SLInit`; que pase la validacion no convierte toda la base en configuraciones probadas.

## Procedencia

Consulta [SECURITY.md](SECURITY.md) para los limites de confianza del actualizador,
los datos que permanecen en el servidor y la informacion que no debe publicarse.

- Programa e interfaz: [sebaxakerhtc/rdpwrap](https://github.com/sebaxakerhtc/rdpwrap), con su [licencia Apache-2.0](LICENSE).
- DLL C++ original: [stascorp/rdpwrap](https://github.com/stascorp/rdpwrap); revision y cambios en `src-wrapper/SOURCE.json` y BUILDING.md.
- Configuraciones: [sebaxakerhtc/rdpwrap.ini](https://github.com/sebaxakerhtc/rdpwrap.ini) y las fuentes indicadas en cada parche. Se conservan autoria y procedencia sin asignar una licencia nueva al material heredado.
- Generador: [llccd/RDPWrapOffsetFinder](https://github.com/llccd/RDPWrapOffsetFinder), con su licencia y dependencias incluidas en sus fuentes.

La documentacion original de Sebaxakerhtc se conserva en [docs/UPSTREAM-README.md](docs/UPSTREAM-README.md) como referencia historica.
