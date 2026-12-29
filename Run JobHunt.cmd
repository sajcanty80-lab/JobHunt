@echo off
rem Double-click to run Job Hunt (same as: powershell -ExecutionPolicy Bypass -File JobHunt.ps1)
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0JobHunt.ps1" %*
echo.
pause
