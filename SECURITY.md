# Seguridad y privacidad

## Repositorio publico

Este repositorio contiene codigo, configuraciones de compatibilidad y ejemplos
genericos. La cuenta propietaria de GitHub, su alias, los commits y los creditos
de los autores son publicos. Los commits de mantenimiento usan el correo
`noreply` de GitHub.

No se deben subir contrasenas, tokens, claves privadas, perfiles RDP, direcciones
de servidores, archivos de clientes, capturas de escritorio ni registros de
produccion. `.gitignore` excluye archivos comunes de credenciales, conexiones
y diagnostico; no sustituye revisar los cambios antes de publicarlos ni retira
archivos que ya estuvieran versionados.

## Datos y conexiones del actualizador

El actualizador consulta GitHub mediante HTTPS para descargar el commit, el
catalogo y el INI. La generacion opcional usa los simbolos de Microsoft para
la DLL concreta. Estas conexiones comunican a sus respectivos proveedores
la direccion IP de origen y los recursos solicitados, incluidos los
identificadores de simbolos necesarios. No hay un servicio de telemetria propio.

Los scripts no solicitan ni suben credenciales RDP, listas de usuarios o copias
de archivos personales. Los respaldos, la instantanea de la DLL, los candidatos
y los registros se guardan localmente. Antes de compartir un registro, revisa
sus rutas, versiones y mensajes de error. El formulario de compatibilidad pide
datos tecnicos de la DLL; no publiques datos de conexion en un issue.

## Confianza y limites

El INI contiene offsets y bytes que RDP Wrapper aplica en memoria del servicio.
Por eso, quien puede modificar el repositorio de actualizaciones debe ser de
confianza. Fijar una descarga a un commit y verificar su SHA-256 evita mezclar
archivos o aceptar datos corruptos; no demuestra que un cambio del mantenedor
sea correcto ni protege frente a una cuenta mantenedora comprometida.

Las tareas de aplicacion se ejecutan como SYSTEM desde carpetas protegidas para
administradores y SYSTEM. Solo se usan los scripts locales del paquete; el
actualizador no descarga scripts para ejecutarlos. El paquete inicial tambien
debe provenir de una fuente de confianza: sus hashes no son una firma de autor.

El actualizador rechaza campos demasiado largos y destinos de registro remotos
o arbitrarios. Verifica el hash de origen antes de convertir el INI a CRLF para
compatibilidad con DLL anteriores, y calcula otro hash para el archivo entregado.
La DLL compilada de este fork limita el registro a `rdpwrap.txt` junto a la DLL
en una unidad local fija y rechaza un archivo de registro que sea un reparse point.
Estas correcciones de la DLL solo se usan al instalar esa compilacion; el
actualizador de INI no sustituye la DLL instalada.

La recuperacion comprueba servicio y puerto, pero eso no demuestra que se pueda
iniciar sesion o usar varias sesiones. Los candidatos conservan su estado sin
verificar hasta registrar esas pruebas. Una compilacion o una revision de
seguridad no es una garantia de ausencia de vulnerabilidades.

## Compilaciones

Los workflows usan runners alojados por GitHub y permisos de contenido de solo
lectura. Las acciones se fijan a commits completos y el checkout no conserva
credenciales Git. No se ejecutan pull requests con `pull_request_target`, ni se
requieren credenciales del servidor para compilar. El paquete incluye archivos
seleccionados del proyecto, no el contenido del equipo que solicita la build.
