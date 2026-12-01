@echo off
rem Installer Version Checker - double-click to start it.
rem Each time, this makes (or refreshes) the Installer Version Checker shortcut in this folder and in the Start menu,
rem then starts Installer Version Checker from it. After the first run you can use the shortcut, the Start menu or
rem a pinned taskbar button instead: they start Installer Version Checker without a console window.
rem The execution-policy bypass applies to Installer Version Checker's own run only; no Windows settings are changed.
rem If Installer Version Checker doesn't open, run   "Installer Version Checker.cmd" debug   to start it in this window and see any errors.
setlocal
set "PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if /i "%~1"=="debug" (
    "%PS%" -NoProfile -ExecutionPolicy Bypass -STA -File "%~dp0Installer-Version-Checker.ps1"
    pause
    exit /b
)
"%PS%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0New-InstallerVersionCheckerShortcut.ps1" -Launch
if errorlevel 1 pause
