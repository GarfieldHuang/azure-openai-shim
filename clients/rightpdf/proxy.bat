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

if "%UPSTREAM_URL%"=="" (
    echo UPSTREAM_URL is empty in config.bat.
    echo Point it at your model server, e.g. https://llm.example.com/v1
    echo.
    pause
    exit /b 1
)
if "%PROXY_PORT%"=="" set "PROXY_PORT=8080"
if "%UPSTREAM_DIALECT%"=="" set "UPSTREAM_DIALECT=openai"

rem A key kept in its own file stays out of config.bat, which is the file people
rem copy around and paste into tickets.
if "%UPSTREAM_API_KEY%"=="" if not "%UPSTREAM_API_KEY_FILE%"=="" call :read_key_file

rem The addon reads UPSTREAM_URL, UPSTREAM_DIALECT, UPSTREAM_API_KEY and
rem MODEL_MAP straight from the environment, which config.bat has just set.
rem Passing them as --set instead would mean quoting a URL and a JSON object
rem through cmd, and cmd would eat the quotes.
set "MITM_OPTS="
if not "%UPSTREAM_PROXY%"=="" set "MITM_OPTS=--mode upstream:%UPSTREAM_PROXY%"

echo.
echo   upstream  %UPSTREAM_URL%  (%UPSTREAM_DIALECT%)
echo   proxy     127.0.0.1:%PROXY_PORT%
echo.

python -c "from mitmproxy.tools.main import mitmdump; mitmdump()" -p %PROXY_PORT% -s "%~dp0rightpdf_rewrite.py" --ssl-insecure --set connection_strategy=lazy --set flow_detail=1 %MITM_OPTS%

echo.
echo mitmproxy exited.
pause
exit /b %errorlevel%

rem Read the first line of UPSTREAM_API_KEY_FILE into UPSTREAM_API_KEY. A
rem relative path resolves next to this script rather than the current
rem directory, which is not searched on a hardened machine anyway.
:read_key_file
set "KEY_PATH=%UPSTREAM_API_KEY_FILE%"
if not exist "%KEY_PATH%" set "KEY_PATH=%~dp0%UPSTREAM_API_KEY_FILE%"
if not exist "%KEY_PATH%" (
    echo   WARNING   key file not found:
    echo             "%UPSTREAM_API_KEY_FILE%"
    echo             Falling back to the key typed into Right PDF.
    exit /b 0
)
set /p UPSTREAM_API_KEY=<"%KEY_PATH%"
if "%UPSTREAM_API_KEY%"=="" echo   WARNING   key file is empty: "%KEY_PATH%"
exit /b 0
