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
if "%UPSTREAM_API_KEY%"=="" if not "%UPSTREAM_API_KEY_FILE%"=="" call :read_key_file UPSTREAM_API_KEY "%UPSTREAM_API_KEY_NAME%"
rem Embeddings may go to their own server, with their own key from the same file.
if not "%EMBED_UPSTREAM_URL%"=="" if "%EMBED_UPSTREAM_API_KEY%"=="" if not "%EMBED_UPSTREAM_API_KEY_NAME%"=="" if not "%UPSTREAM_API_KEY_FILE%"=="" call :read_key_file EMBED_UPSTREAM_API_KEY "%EMBED_UPSTREAM_API_KEY_NAME%"

rem The bundled mitmdump.exe carries its own Python, so a machine with no
rem Python at all still works. Fall back to an installed mitmproxy otherwise.
rem
rem Branch with goto, not if/else blocks. cmd reads a whole ( ... ) block in one
rem go and decides where it ends by counting quotes, so a nested-quote line such
rem as python -c "...mitmdump()" leaves that ")" outside any quotes and closes
rem the block early - and it does so while parsing, even on the branch that is
rem never taken, which broke the bundled path for everyone.
set "MITM=%~dp0mitmproxy\mitmdump.exe"
if exist "%MITM%" goto :runtime_bundled
where python >nul 2>&1
if errorlevel 1 goto :no_runtime
set "RUNTIME=python"
goto :runtime_ready
:runtime_bundled
set "RUNTIME=bundled"
:runtime_ready

rem The addon reads UPSTREAM_URL, UPSTREAM_DIALECT, UPSTREAM_API_KEY, MODEL_MAP
rem and FORCE_ANSWER_LANGUAGE straight from the environment, which config.bat
rem has just set. Passing them as --set instead would mean quoting a URL and a
rem JSON object through cmd, and cmd would eat the quotes.
set "MITM_OPTS="
if not "%UPSTREAM_PROXY%"=="" set "MITM_OPTS=--mode upstream:%UPSTREAM_PROXY%"

echo.
echo   upstream  %UPSTREAM_URL%  (%UPSTREAM_DIALECT%)
if not "%EMBED_UPSTREAM_URL%"=="" echo   embedding %EMBED_UPSTREAM_URL%
echo   proxy     127.0.0.1:%PROXY_PORT%
echo   runtime   %RUNTIME%
echo.

rem Listen on loopback only. The default, every interface, would let any machine
rem on the network use this proxy - and the proxy attaches the upstream key to
rem every request it forwards, so that is open access to the model with your
rem credentials. It is also what makes Windows Firewall stop and ask, a prompt
rem that group policy usually leaves greyed out.
if "%RUNTIME%"=="python" goto :launch_python
"%MITM%" --listen-host 127.0.0.1 -p %PROXY_PORT% -s "%~dp0rightpdf_rewrite.py" --ssl-insecure --set connection_strategy=lazy --set flow_detail=1 %MITM_OPTS%
goto :exited
:launch_python
python -c "from mitmproxy.tools.main import mitmdump; mitmdump()" --listen-host 127.0.0.1 -p %PROXY_PORT% -s "%~dp0rightpdf_rewrite.py" --ssl-insecure --set connection_strategy=lazy --set flow_detail=1 %MITM_OPTS%
:exited
echo.
echo mitmproxy exited.
pause
exit /b %errorlevel%

rem Neither runtime is available.
:no_runtime
echo Neither mitmproxy\mitmdump.exe nor python was found.
echo Put the bundled mitmproxy folder next to this script, or install
echo Python 3.11+ and let rightpdf-ai.bat install mitmproxy.
echo.
pause
exit /b 1

rem call :read_key_file VAR NAME - fill VAR from UPSTREAM_API_KEY_FILE. The file
rem holds one NAME=value line per key, so several upstreams can share it, and
rem NAME picks the line. Lines starting with # are comments.
rem With no name set, the whole first line is the key (the older format).
rem A relative path resolves next to this script rather than the current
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
if "%~2"=="" goto :key_first_line
rem tokens=1,* keeps any "=" inside the key itself.
for /f "usebackq eol=# tokens=1,* delims==" %%A in ("%KEY_PATH%") do if /i "%%A"=="%~2" set "%~1=%%B"
if not defined %~1 echo   WARNING   no %~2=... line with a value in "%KEY_PATH%"
exit /b 0
:key_first_line
set /p %~1=<"%KEY_PATH%"
if not defined %~1 echo   WARNING   key file is empty: "%KEY_PATH%"
exit /b 0
