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

set "USB_DEVICE="
set "TCP_DEVICE="
set "DEVICE_IP="
set "ADB_CONNECT="
set "ADB_PORT=5555"

rem --- 1. Detecta dispositivos: USB (sem ":") e TCP (com ":") ---
for /f "skip=1 tokens=1,2" %%A in ('adb devices') do (
    if "%%B"=="device" (
        echo %%A| find ":" >nul
        if errorlevel 1 (
            if not defined USB_DEVICE set "USB_DEVICE=%%A"
        ) else (
            if not defined TCP_DEVICE set "TCP_DEVICE=%%A"
        )
    )
)

rem --- Sem USB: usa o dispositivo ja conectado por TCP, se houver ---
if not defined USB_DEVICE (
    if defined TCP_DEVICE (
        set "ADB_CONNECT=!TCP_DEVICE!"
        echo =^> Nenhum dispositivo USB; usando !ADB_CONNECT! ja conectado via TCP.
    ) else (
        echo nenhum dispositivo Android conectado ^(USB ou TCP^). 1>&2
    )
    goto :run
)

rem --- 2. Obtem o IP do dispositivo USB na rede local ---
rem 2a) interface wlan0
for /f "usebackq tokens=1,2" %%A in (`adb -s !USB_DEVICE! shell ip -4 addr show wlan0`) do (
    if "%%A"=="inet" if not defined DEVICE_IP (
        for /f "delims=/" %%I in ("%%B") do set "DEVICE_IP=%%I"
    )
)

rem 2b) fallback: IP de origem da rota padrao
if not defined DEVICE_IP (
    for /f "usebackq delims=" %%L in (`adb -s !USB_DEVICE! shell ip route get 1.1.1.1`) do (
        if not defined DEVICE_IP call :parse_route %%L
    )
)

if not defined DEVICE_IP (
    echo Aviso: nao foi possivel detectar o IP do dispositivo. 1>&2
    if defined TCP_DEVICE set "ADB_CONNECT=!TCP_DEVICE!"
    goto :run
)
echo =^> IP detectado: !DEVICE_IP!

set "ADB_CONNECT=!DEVICE_IP!:!ADB_PORT!"

rem --- 3. Garante a conexao TCP ---
call :check_tcp
if defined TCP_OK (
    echo =^> !ADB_CONNECT! ja esta conectado via TCP, pulando 'adb tcpip'.
    goto :run
)

echo =^> Habilitando adb via TCP na porta !ADB_PORT!...
adb -s !USB_DEVICE! tcpip !ADB_PORT!

set "TRIES=0"
:connect_loop
rem espera ~1s (o adbd reinicia apos o tcpip)
ping -n 2 127.0.0.1 >nul
echo =^> Conectando via TCP em !ADB_CONNECT!...
adb connect !ADB_CONNECT! >nul 2>&1
call :check_tcp
if defined TCP_OK goto :run
set /a TRIES+=1
if !TRIES! lss 5 goto :connect_loop

echo Aviso: nao foi possivel conectar em !ADB_CONNECT!; seguindo sem adb via rede. 1>&2
set "ADB_CONNECT="

:run
docker compose run --rm -e "ADB_CONNECT=!ADB_CONNECT!" godot "!ACTION!"
exit /b !errorlevel!

rem ---------------------------------------------------------------

:check_tcp
set "TCP_OK="
for /f "skip=1 tokens=1,2" %%A in ('adb devices') do (
    if "%%A"=="!ADB_CONNECT!" if "%%B"=="device" set "TCP_OK=1"
)
exit /b 0

:parse_route
rem Procura a palavra seguinte a "src" na saida de 'ip route'
set "PREV="
for %%W in (%*) do (
    if "!PREV!"=="src" if not defined DEVICE_IP set "DEVICE_IP=%%W"
    set "PREV=%%W"
)
exit /b 0

:usage
echo Uso: %~nx0 ^<action^> 1>&2
exit /b 1