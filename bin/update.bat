@echo off
rem Modified by kingjumper fork: use exact-version detection and independent recovery.
if exist "%~dp0..\scripts\ACTUALIZAR-AUTOMATICAMENTE.cmd" goto :run
echo Automatic updater not found. Extract the complete fork package first.
pause
exit /b 1
:run
call "%~dp0..\scripts\ACTUALIZAR-AUTOMATICAMENTE.cmd"
exit /b %errorlevel%
