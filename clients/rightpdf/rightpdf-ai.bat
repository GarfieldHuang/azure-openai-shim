@echo off
rem One-click launcher: start Right PDF Pro with its AI Assistant pointed at
rem your own model server. Double-clicking this is the whole procedure.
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
    echo Right PDF was not found at:
    echo   "%RIGHTPDF_EXE%"
    echo Fix RIGHTPDF_EXE in config.bat.
    echo.
    pause
    exit /b 1
)

rem The bundled mitmdump.exe carries its own Python. Only fall back to a system
rem Python, and only then need pip, when it is absent.
if not exist "%~dp0mitmproxy\mitmdump.exe" call :need_python
if errorlevel 1 exit /b 1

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

rem Only now is the certificate guaranteed to exist: mitmproxy writes it on its
rem first start. Checking earlier would report it missing on a fresh machine and
rem send people off to install a file that is not there yet.
call :check_ca

rem Only this process tree sees the proxy setting, so nothing else on the
rem machine is redirected. Right PDF inherits it from here, which is why
rem opening Right PDF from the Start menu will not work - run this instead.
set "HTTPS_PROXY=http://127.0.0.1:%PROXY_PORT%"
set "HTTP_PROXY=http://127.0.0.1:%PROXY_PORT%"

echo.
echo Starting Right PDF...
start "" "%RIGHTPDF_EXE%"
echo.
echo Done. Close the rightpdf-proxy window when you are finished.
echo.
echo In Right PDF: Preferences - Generative AI - Microsoft Azure OpenAI
echo   Endpoint            https://rightpdf-shim.openai.azure.com/
echo   API key             any non-empty value
echo   Chat deployment     gpt-4o
echo   Embedding deploy    text-embedding-ada-002
echo   Azure RBAC          leave unchecked
echo.
rem Full path: Git for Windows can put GNU coreutils ahead of System32, and its
rem `timeout` rejects "/t" - the window would then close before anyone reads
rem the settings above.
"%SystemRoot%\System32\timeout.exe" /t 30 >nul
exit /b 0

:proxy_failed
echo.
echo The proxy never came up on 127.0.0.1:%PROXY_PORT%.
echo Check the rightpdf-proxy window for the error.
echo.
pause
exit /b 1

rem Returns errorlevel 0 when something is listening on PROXY_PORT. netstat
rem rather than a script, so this works before any interpreter is available.
:port_open
netstat -an | findstr /c:"LISTENING" | findstr /c:":%PROXY_PORT% " >nul 2>&1
exit /b %errorlevel%

rem Right PDF's libcurl links schannel, so it validates the proxy's certificate
rem against the Windows store. Without the CA it refuses the connection and
rem reports only "network error or bad endpoint setting", which costs an hour.
rem Compare errorlevel numerically: certutil reports failure as a negative
rem HRESULT, and `if errorlevel 1` ("greater than or equal to 1") never fires.
:check_ca
certutil -user -verifystore Root mitmproxy >nul 2>&1
if "%errorlevel%"=="0" exit /b 0
set "CA_FILE=%USERPROFILE%\.mitmproxy\mitmproxy-ca-cert.cer"
if not exist "%CA_FILE%" (
    echo.
    echo   WARNING   mitmproxy has not written its certificate yet.
    echo             Run this again once the proxy has started.
    exit /b 0
)
echo.
echo   This redirect works by decrypting Right PDF's own HTTPS connection, so
echo   Windows has to trust the certificate mitmproxy presents. That means
echo   adding its CA to YOUR user's trusted roots - no administrator needed,
echo   and removable with:  certutil -user -delstore Root mitmproxy
echo.
echo   Anything running as you will then trust certificates signed by that CA,
echo   whose private key sits in %%USERPROFILE%%\.mitmproxy. Say no and the AI
echo   features simply will not connect.
echo.
choice /C YN /N /M "   Add it to your certificate store now? [Y/N] "
if errorlevel 2 (
    echo   Skipped. Right PDF will report a network error until this is done.
    exit /b 0
)
certutil -user -addstore Root "%CA_FILE%" >nul 2>&1
if "%errorlevel%"=="0" (
    echo   Certificate installed.
) else (
    echo   certutil failed. Install it by hand:
    echo     certutil -user -addstore Root "%CA_FILE%"
)
exit /b 0

rem Only reached when the bundled binary is missing.
:need_python
where python >nul 2>&1
if errorlevel 1 (
    echo mitmproxy\mitmdump.exe is missing and python is not on PATH.
    echo Either restore the bundled mitmproxy folder next to this script, or
    echo install Python 3.11+.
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
exit /b 0
