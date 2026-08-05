@echo off
rem The redirector itself, in its own window. rightpdf-ai.bat starts this when
rem nothing is listening on PROXY_PORT yet; you can also run it directly.
rem Closing this window stops the redirect.
rem
rem ASCII only - cmd.exe reads batch files in the OEM code page.
rem Paths go through %~dp0: hardened machines set
rem NoDefaultCurrentDirectoryInExePath=1, and then cmd cannot find a file by
rem bare name even in the directory it just cd'd into.

setlocal
cd /d "%~dp0"
title rightpdf-proxy - close this window to stop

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

set "MITM_OPTS=--set shim_target=%SHIM_TARGET% --set connection_strategy=lazy --set flow_detail=1"
if not "%UPSTREAM_PROXY%"=="" set "MITM_OPTS=%MITM_OPTS% --mode upstream:%UPSTREAM_PROXY%"

echo.
echo   shim   %SHIM_TARGET%
echo   proxy  127.0.0.1:%PROXY_PORT%
echo.

python -c "from mitmproxy.tools.main import mitmdump; mitmdump()" -p %PROXY_PORT% -s "%~dp0rightpdf_rewrite.py" --ssl-insecure %MITM_OPTS%

echo.
echo mitmproxy exited.
pause
