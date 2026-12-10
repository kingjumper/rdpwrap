# Generar una entrada cuando falta una DLL

El actualizador puede preparar un candidato para una version de `termsrv.dll` que aun no aparece en el catalogo. El generador se distribuye compilado desde fuentes fijadas; durante la actualizacion no se descarga ni ejecuta un programa encontrado en Internet.

1. Se detectan la version numerica, arquitectura PE y SHA-256 de la DLL real.
2. Se intenta encontrar primero la entrada exacta en el catalogo del fork.
3. Si se habilito la generacion y la entrada falta, se comprueban los hashes del generador local y de sus dependencias.
4. Se copia la DLL a una carpeta protegida y se ejecuta `RDPWrapOffsetFinder.exe <instantanea-termsrv.dll>`. Esta variante necesita el PDB correspondiente de Microsoft y escribe su propuesta en la salida estandar.
5. Se rechazan errores, versiones distintas, arquitecturas distintas, secciones incompletas, direcciones fuera de la imagen, codigos inexistentes y conflictos. Un codigo de salida cero por si solo no significa exito.
6. Se combina el resultado con el INI base y se conserva `candidate.json` con el SHA-256 analizado y estado `generated-unverified`. El proceso de aplicacion y recuperacion existente se encarga del cambio de servicio.

No se usa la variante `_nosymbol`. Tampoco se reutilizan offsets anteriores cambiandoles el numero de version. El proceso tiene un limite de 180 segundos, una cache de simbolos por intento y usa `https://msdl.microsoft.com/download/symbols` solamente para buscar simbolos. Si no hay PDB o cambia una funcion/patron que reconoce la herramienta, se cancela sin detener `TermService`.

La validacion estructural y el arranque de un listener no demuestran que funcionen la autenticacion o las sesiones simultaneas. Un cambio futuro puede requerir actualizar el generador, los PatchCodes o la propia DLL Wrapper. La generacion automatica reduce la espera cuando los patrones siguen siendo compatibles; no garantiza compatibilidad perpetua.

## Compilar el generador

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts/Build-OffsetFinder.ps1
```

Requiere CMake, Visual Studio 2022 con C++ y Windows SDK con **Debugging Tools for Windows x64**. El script compila Zydis estatico a partir del commit fijado. Se puede proporcionar `-DebuggerDirectory` con una instalacion del SDK que contenga `dbghelp.dll` y `symsrv.dll`. Un paquete listo contiene `generator/manifest.json`, el EXE y ambas DLL del SDK, ademas de `symsrv.yes` y avisos de licencia. Respeta las condiciones de redistribucion del SDK al publicar esos archivos.

La configuracion y el candidato nunca se marcan automaticamente como probados por la presencia de un archivo o un puerto abierto.

La compilacion del fork usa salida estandar sin buffer: el codigo original termina con `ExitProcess`, que puede descartar la salida de `printf` cuando se redirige a una tuberia. Esto permite capturar el INI completo en tareas sin una consola visible; una salida vacia sigue siendo un fallo de validacion.

## Procedencia

- [llccd/RDPWrapOffsetFinder, commit 47b624b](https://github.com/llccd/RDPWrapOffsetFinder/tree/47b624bf0d2b6e13573e50152b0398eca9fac4ed), licencia MIT incluida en `src-offsetfinder/LICENSE`.
- [Zydis, commit 938b515](https://github.com/zyantific/zydis/tree/938b5158fd7db5043f88285b23470c8b3b02108a), dependencia fijada por CMake.
- Fuentes incluidas de la variante con simbolos: `src-offsetfinder/`. Las variantes sin simbolos no forman parte de esta compilacion.
