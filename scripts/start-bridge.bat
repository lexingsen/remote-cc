@echo off
setlocal
rem Start the local Claude bridge and its rathole tunnel.
rem The one-time pairing code is printed in the "CCBridge Server" window.
rem Install path defaults to C:\ccbridge; override it with CCBRIDGE_HOME.

set "REPO=%~dp0.."
if "%CCBRIDGE_HOME%"=="" set "CCBRIDGE_HOME=C:\ccbridge"

set "BIN=%REPO%\server\target\release\ccbridge.exe"
if not exist "%BIN%" set "BIN=%REPO%\server\target\debug\ccbridge.exe"

start "CCBridge Server" /min "%BIN%" serve
start "CCBridge Tunnel" /min "%CCBRIDGE_HOME%\bin\rathole.exe" -c "%CCBRIDGE_HOME%\rathole\client.toml"
