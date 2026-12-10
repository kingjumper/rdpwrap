# Validacion de esta revision

## Realizada localmente

- 24 pruebas Python: combinacion del INI, conflictos, metadatos, catalogo y sincronizacion sin adopcion.
- 16 casos de autodeteccion en Windows PowerShell 5.1.
- 15 casos de validacion de candidatos generados.
- 8 casos de cambio/restauracion con servicios y tareas simulados.
- 5 casos del mantenimiento al arrancar, con registro/servicios simulados.
- Encabezados PE, distincion AMD64/ARM64 y rechazo de archivo truncado.
- Construccion de definiciones de tareas SYSTEM y carpetas con ACL protegida, sin registrar las tareas.
- Comprobacion real de solo lectura del sistema: Windows 19045.7940, DLL 10.0.19041.7940 x64; seleccion de la entrada candidate.
- Compilacion x86/x64 de la DLL C++ con Zig 0.13.0 y comprobacion estatica de arquitectura/exports, sin cargarla.
- Compilacion x64 del generador con Zig y las fuentes/dependencias fijadas, sin ejecutarlo.

Las pruebas del actualizador no detuvieron servicios ni registraron tareas reales.

## Pendiente

- Ejecutar los workflows en el fork de GitHub: compilacion MSVC y doble reconstruccion con /Brepro.
- Completar el paquete del generador con las DLL del SDK de Windows y probar recuperacion real de simbolos. Esas dependencias no estan disponibles en el entorno local.
- Probar autenticacion RDP y sesiones simultaneas con la configuracion o DLL compilada en una maquina de prueba recuperable.
- Compilar la interfaz/instalador Delphi si se dispone de RAD Studio y reconstruir sus recursos embebidos antes de distribuirlos como nuevas compilaciones.

La entrada 10.0.19041.7940 x64 y las entradas autogeneradas mantienen sus estados candidate/generated-unverified. El actualizador no instala las DLL compiladas de este repositorio automaticamente.
