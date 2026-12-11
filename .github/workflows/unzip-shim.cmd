@echo off
rem Companion launcher for unzip-shim.ps1: makes the shim callable as
rem plain `unzip` from Git Bash (which is how flutter-action invokes
rem it) and from cmd/PowerShell. The workflow copies this file as
rem `unzip.cmd` and unzip-shim.ps1 as `unzip.ps1` into the same
rem directory, so %~dp0unzip.ps1 resolves there.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0unzip.ps1" %*
