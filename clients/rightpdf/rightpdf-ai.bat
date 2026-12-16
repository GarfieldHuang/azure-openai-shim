@echo off
rem One-click launcher: start Right PDF Pro with its AI Assistant pointed at
rem the shim.
rem
rem Re-runnable. The redirector lives in its own window (proxy.bat), so closing
rem Right PDF and running this again just reopens it against the proxy that is
rem already up. Stop redirecting by closing the rightpdf-proxy window.
rem
rem ASCII only - cmd.exe reads batch files in the OEM code page.
rem Paths go through %~dp0: hardened machines set
rem NoDefaultCurrentDirectoryInExePath=1, and then cmd cannot find a file by
rem bare name even in the directory it just cd'd into - `call config.bat` fails
rem and every setting reads back empty.

setlocal
cd /d "%~dp0"
title rightpdf-ai

if not exist "%~dp0config.bat" (
    echo config.bat not found.
    echo Copy config.example.bat to config.bat and edit it, then run this again.
    echo.
    pause
    exit /b 1
)
call "%~dp0config.bat"

if "%UPSTREAM_URL%"=="" (
    echo UPSTREAM_URL is empty in config.bat.
    echo Point it at your model server, e.g. https://llm.example.com/v1
    echo.
    pause
    exit /b 1
)
if "%UPSTREAM_DIALECT%"=="" set "UPSTREAM_DIALECT=openai"
if "%PROXY_PORT%"=="" set "PROXY_PORT=8080"

rem Quote the echoed path: cmd expands variables while parsing the whole
rem parenthesised block, so the ")" in "Program Files (x86)" would close the
rem block early and leave the rest of the path as a stray command. Quotes are
rem honoured by that parser; without them this breaks even when the file exists.
if not exist "%RIGHTPDF_EXE%" (
    echo RIGHTPDF_EXE does not exist:
    echo   "%RIGHTPDF_EXE%"
    echo Fix the path in config.bat.
    echo.
    pause
    exit /b 1
)

where python >nul 2>&1
if errorlevel 1 (
    echo python is not on PATH. Install Python 3.11+ and try again.
    echo.
    pause
    exit /b 1
)

python -c "import mitmproxy" >nul 2>&1
if errorlevel 1 (
    echo Installing mitmproxy into your user site-packages...
    python -m pip install --user --quiet mitmproxy
    if errorlevel 1 (
        echo pip install failed.
        echo.
        pause
        exit /b 1
    )
)

rem Right PDF's libcurl links schannel, so it validates the proxy's certificate
rem against the Windows store and a missing CA surfaces only as "network error
rem or bad endpoint setting" - worth naming before that costs anyone an hour.
rem Installing a root CA is the user's call, so only warn.
rem Compare numerically: certutil reports failure as a negative HRESULT, and
rem `if errorlevel 1` means ">= 1", so it would never fire on -2146893807.
certutil -user -verifystore Root mitmproxy >nul 2>&1
if not "%errorlevel%"=="0" (
    echo   WARNING   mitmproxy's CA is not in your certificate store.
    echo             Right PDF will refuse the connection. Install it with:
    echo.
    echo               certutil -user -addstore Root "%%USERPROFILE%%\.mitmproxy\mitmproxy-ca-cert.cer"
    echo.
    echo             The cert appears after mitmproxy has run once. See README.md.
    echo.
)

echo.
echo   upstream  %UPSTREAM_URL%  (%UPSTREAM_DIALECT%)
echo   endpoint  https://rightpdf-shim.openai.azure.com/  ^<- type this into Right PDF
echo.

call :port_open
if not errorlevel 1 goto :ready
echo   proxy     starting on 127.0.0.1:%PROXY_PORT%
start "" /min "%~dp0proxy.bat"

set "WAITED=0"
:wait
call :port_open
if not errorlevel 1 goto :ready
set /a WAITED+=1
if %WAITED% GEQ 40 goto :proxy_failed
ping -n 2 127.0.0.1 >nul
goto :wait

:ready
echo   proxy     up on 127.0.0.1:%PROXY_PORT%
echo.

rem Only this process tree sees the proxy setting, so nothing else on the
rem machine is redirected. Right PDF inherits it from here, which is why
rem opening Right PDF from the Start menu will not work - run this instead.
set "HTTPS_PROXY=http://127.0.0.1:%PROXY_PORT%"
set "HTTP_PROXY=http://127.0.0.1:%PROXY_PORT%"

echo Starting Right PDF...
start "" "%RIGHTPDF_EXE%"
echo.
echo Done. Close the rightpdf-proxy window when you are finished.
exit /b 0

:proxy_failed
echo.
echo The proxy never came up on 127.0.0.1:%PROXY_PORT%.
echo Check the rightpdf-proxy window for the error.
echo.
pause
exit /b 1

rem Returns errorlevel 0 when something is listening on PROXY_PORT.
:port_open
python -c "import socket,sys; sys.exit(0 if socket.socket().connect_ex(('127.0.0.1',%PROXY_PORT%))==0 else 1)"
exit /b %errorlevel%
