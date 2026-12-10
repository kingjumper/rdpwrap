# Validacion de esta revision

## Realizada localmente

- 26 pruebas Python: combinacion del INI, conflictos, metadatos, catalogo, sincronizacion sin adopcion y formato publicado CRLF sin BOM.
- 24 casos de autodeteccion, seguridad del INI y normalizacion CRLF en Windows PowerShell 5.1.
- 13 pruebas nativas del lector INI: formatos, limites, rechazo de entradas invalidas y lectura del INI real, sin cargar la DLL Wrapper.
- 16 casos de validacion de candidatos generados, incluida salida vacia con codigo de proceso cero.
- 8 casos de cambio/restauracion con servicios y tareas simulados.
- 8 casos del mantenimiento al arrancar, con registro/servicios simulados. Incluyen INI LF, mixto y con BOM para `10.0.20348.6016`, aun con listener disponible, y verifican que CRLF evita otra aplicacion en la siguiente comprobacion.
- Encabezados PE, distincion AMD64/ARM64 y rechazo de archivo truncado.
- Construccion de definiciones de tareas SYSTEM y carpetas con ACL protegida, sin registrar las tareas.
- Comprobacion de solo lectura de la seleccion exacta de una entrada candidata, sin publicar el inventario del equipo de prueba.
- Compilacion x86/x64 de la DLL C++ con Zig 0.13.0 y comprobacion estatica de arquitectura/exports, sin cargarla.
- Compilacion x64 del generador con Zig y las fuentes/dependencias fijadas, sin ejecutarlo.

Las pruebas del actualizador no detuvieron servicios ni registraron tareas reales.

El INI publico y el catalogo se regeneraron para publicar CRLF. La comprobacion
`build_ini.py --check` compara bytes y rechaza LF o BOM aunque el texto normalizado
coincida. No se cambiaron los offsets por esta correccion de formato.

## Compilaciones anteriores verificadas en GitHub Actions

- [Validate INI](https://github.com/kingjumper/rdpwrap/actions/runs/48468675572): ambos jobs correctos.
- [Build source artifacts](https://github.com/kingjumper/rdpwrap/actions/runs/48468675620): compilacion MSVC x86/x64, doble reconstruccion con /Brepro y comprobacion de exports correctas.
- Herramientas registradas: MSVC 14.44.35207, MSBuild 17.14.60.43110 y Windows SDK 10.0.26100.0.
- Paquete completo del generador con dbghelp.dll y symsrv.dll del SDK. Se descargaron y verificaron el hash del ZIP y los 37 archivos de su manifiesto.

## Generacion real sin aplicar cambios

Se detecto y corrigio la perdida de stdout del generador al usar redireccion:
`ExitProcess` no vaciaba el buffer de la biblioteca C. Con stdout sin buffer,
la compilacion local corregida produjo un candidato completo de 608 bytes
para `10.0.19041.7940 x64`, aceptado por el validador y combinado con la base.
La prueba solo uso una copia de la DLL y simbolos; no modifico servicios,
tareas ni el INI instalado.

El candidato generado difiere del aporte comunitario en `LocalOnlyOffset.x64`
(`93311` frente a `93051`) y `SLInitOffset.x64` (`2A18C` frente a `29F1C`).
No se sustituyo el aporte comunitario ni se declara equivalencia entre ambos.
Esta diferencia requiere una prueba funcional sobre la DLL concreta antes de
considerar cualquiera de esas configuraciones como probada.

## Pendiente

La entrada `10.0.20348.6016 x64` de Windows Server 2022 se incorporo desde
el [aporte comunitario](https://github.com/stascorp/rdpwrap/issues/4585#issuecomment-7554783087).
Se comprueban estructura, referencias PatchCodes y la inclusion en el catalogo
con estado `candidate`, `tested=false`. No se dispone de una prueba propia de
acceso RDP o multisesion para esa DLL.

- Probar autenticacion RDP y sesiones simultaneas con la configuracion o DLL compilada en una maquina de prueba recuperable.
- Compilar la interfaz/instalador Delphi si se dispone de RAD Studio y reconstruir sus recursos embebidos antes de distribuirlos como nuevas compilaciones.

La entrada 10.0.19041.7940 x64 y las entradas autogeneradas mantienen sus estados candidate/generated-unverified. El actualizador no instala las DLL compiladas de este repositorio automaticamente.
