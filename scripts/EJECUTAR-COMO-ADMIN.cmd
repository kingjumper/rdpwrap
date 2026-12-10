@echo off
setlocal
set "RDP_FIX_PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if exist "%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe" set "RDP_FIX_PS=%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe"
"%RDP_FIX_PS%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0Actualizar-RDPWrapper.ps1"
if errorlevel 1 echo ERROR: Revisa el mensaje anterior. No cierres esta ventana sin leerlo.
echo.
pause
