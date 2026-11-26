@echo off
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0bin\lab.ps1" %*
exit /b %ERRORLEVEL%
