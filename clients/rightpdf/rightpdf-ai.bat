@echo off
rem One-click launcher: start Right PDF Pro with its AI Assistant pointed at
rem the shim. ASCII only - cmd.exe reads batch files in the OEM code page.
rem
rem Right PDF is launched detached; mitmproxy then runs in THIS window, so
rem closing this window is how you stop the redirect. See README.md.

setlocal
cd /d "%~dp0"
title rightpdf-ai

rem Everything below addresses files through %~dp0 rather than by bare name.
rem Hardened machines set NoDefaultCurrentDirectoryInExePath=1, which stops cmd
rem searching the current directory, so `call config.bat` fails with "not
rem recognized as an internal or external command" even right after cd'ing here,
rem and every setting silently reads back empty.
if not exist "%~dp0config.bat" (
    echo config.bat not found.
    echo Copy config.example.bat to config.bat and edit it, then run this again.
    echo.
    pause
    exit /b 1
)
call "%~dp0config.bat"

if "%SHIM_TARGET%"=="" (
    echo SHIM_TARGET is empty in config.bat.
    echo Put the address start.sh printed on the server machine there.
    echo.
    pause
    exit /b 1
)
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

rem Only this process tree sees the proxy setting, so nothing else on the
rem machine is affected.
set "HTTPS_PROXY=http://127.0.0.1:%PROXY_PORT%"
set "HTTP_PROXY=http://127.0.0.1:%PROXY_PORT%"

set "MITM_OPTS=--set shim_target=%SHIM_TARGET% --set connection_strategy=lazy --set flow_detail=1"
if not "%UPSTREAM_PROXY%"=="" set "MITM_OPTS=%MITM_OPTS% --mode upstream:%UPSTREAM_PROXY%"

echo.
echo   shim      %SHIM_TARGET%
echo   proxy     127.0.0.1:%PROXY_PORT%
echo   endpoint  https://proxy.openai.azure.com/   ^<- type this into Right PDF
echo.
echo Starting Right PDF...
start "" "%RIGHTPDF_EXE%"

echo Starting mitmproxy. Close this window to stop the redirect.
echo.
python -c "from mitmproxy.tools.main import mitmdump; mitmdump()" -p %PROXY_PORT% -s "%~dp0rightpdf_rewrite.py" --ssl-insecure %MITM_OPTS%

echo.
echo mitmproxy exited.
pause
