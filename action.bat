@echo off
setlocal EnableExtensions EnableDelayedExpansion
chcp 65001 >nul

rem Uso: action.bat <action>
if "%~1"=="" goto :usage
if not "%~2"=="" goto :usage
set "ACTION=%~1"

rem Verifica dependencias
where adb >nul 2>&1 || (echo Erro: 'adb' nao encontrado no PATH. 1>&2 & exit /b 1)
where docker >nul 2>&1 || (echo Erro: 'docker' nao encontrado no PATH. 1>&2 & exit /b 1)

rem Detecta dispositivo conectado via USB (serial sem ":")
set "USB_DEVICE="
set "ADB_PORT=5555"
for /f "skip=1 tokens=1,2" %%A in ('adb devices') do (
    if "%%B"=="device" (
        echo %%A| find ":" >nul || if not defined USB_DEVICE set "USB_DEVICE=%%A"
    )
)

if not defined USB_DEVICE (
    echo nenhum dispositivo Android conectado via USB. 1>&2
    goto :run
)

rem Obtem endereco IP do dispositivo (interface Wi-Fi wlan0)
set "DEVICE_IP="
for /f "usebackq tokens=1,2" %%A in (`adb -s !USB_DEVICE! shell ip -4 addr show wlan0`) do (
    if "%%A"=="inet" if not defined DEVICE_IP (
        for /f "delims=/" %%I in ("%%B") do set "DEVICE_IP=%%I"
    )
)

rem Fallback: IP de origem da rota usada para sair para a rede
if not defined DEVICE_IP (
    for /f "usebackq delims=" %%L in (`adb -s !USB_DEVICE! shell ip route get 1.1.1.1`) do (
        if not defined DEVICE_IP call :parse_route %%L
    )
)
echo =^> IP detectado: !DEVICE_IP!

set "ADB_CONNECT=!DEVICE_IP!:!ADB_PORT!"

rem Verifica se ja esta conectado via TCP
set "TCP_OK="
for /f "skip=1 tokens=1,2" %%A in ('adb devices') do (
    if "%%A"=="!ADB_CONNECT!" if "%%B"=="device" set "TCP_OK=1"
)

if defined TCP_OK (
    echo =^> !ADB_CONNECT! ja esta conectado via TCP, pulando 'adb tcpip'.
) else (
    echo =^> Habilitando adb via TCP na porta !ADB_PORT!...
    adb -s !USB_DEVICE! tcpip !ADB_PORT!
    echo =^> Conectando via TCP em !ADB_CONNECT!...
    adb connect !ADB_CONNECT!
)

:run
docker compose run --rm godot "!ACTION!"
exit /b %errorlevel%

:parse_route
rem Procura a palavra seguinte a "src" na saida de 'ip route'
set "PREV="
for %%W in (%*) do (
    if "!PREV!"=="src" if not defined DEVICE_IP set "DEVICE_IP=%%W"
    set "PREV=%%W"
)
goto :eof

:usage
echo Uso: %~nx0 ^<action^> 1>&2
exit /b 1
