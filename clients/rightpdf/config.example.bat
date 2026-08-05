@echo off
rem Copy this file to config.bat and edit it. config.bat is gitignored.
rem ASCII only - cmd.exe reads batch files in the OEM code page.

rem Public address of the shim, as printed by start.sh on the server machine.
rem A bare host, host:port, or a full URL are all accepted.
set "SHIM_TARGET=your-tunnel-name.trycloudflare.com"

rem Local port for mitmproxy. Change only if something else already uses it.
set "PROXY_PORT=8080"

rem Right PDF Pro executable.
set "RIGHTPDF_EXE=C:\Program Files (x86)\ZEON\Right PDF\Right PDF Pro\bin\RightPDFEditor.exe"

rem Corporate proxy that mitmproxy itself must go through to reach the
rem internet, e.g. http://proxy.example.com:8080. Leave blank for a direct
rem connection.
set "UPSTREAM_PROXY="
