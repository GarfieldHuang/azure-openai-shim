@echo off
rem Copy this file to config.bat and edit it. config.bat is gitignored.
rem ASCII only - cmd.exe reads batch files in the OEM code page.

rem --- Where the model actually lives ----------------------------------------
rem Base URL of your server, including any path prefix it serves under.
rem   on-prem / vLLM / LM Studio   https://llm.example.com/v1
rem   this repo's shim via tunnel  https://your-tunnel.trycloudflare.com
set "UPSTREAM_URL=https://llm.example.com/v1"

rem openai = translate Azure -> OpenAI (deployment becomes the model in the
rem          body, api-key becomes Authorization: Bearer, api-version dropped)
rem azure  = the upstream already speaks Azure, e.g. this repo's shim
set "UPSTREAM_DIALECT=openai"

rem --- Credentials ------------------------------------------------------------
rem Leave this EMPTY to reuse whatever key you type into Right PDF's own
rem settings dialog, which keeps it out of this plaintext file. Fill it in only
rem if you would rather the key live here than in Right PDF.
set "UPSTREAM_API_KEY="

rem Or keep the key in its own file, first line only. A relative path resolves
rem next to this config file. Used only when UPSTREAM_API_KEY above is empty.
set "UPSTREAM_API_KEY_FILE="

rem Which line of that file to use. The file holds one NAME=value per line,
rem for example:
rem     MM_API_KEY=sk-...
rem     MAIAGENT_API_KEY=...
rem Leave empty if the file is just the bare key on its first line.
set "UPSTREAM_API_KEY_NAME="

rem Optional: send embeddings somewhere else, e.g. when the chat gateway has no
rem embedding model. Same dialect as UPSTREAM_URL. The key comes from the line
rem EMBED_UPSTREAM_API_KEY_NAME names in UPSTREAM_API_KEY_FILE, or set
rem EMBED_UPSTREAM_API_KEY directly. Leave the URL empty to send everything to
rem UPSTREAM_URL.
set "EMBED_UPSTREAM_URL="
set "EMBED_UPSTREAM_API_KEY="
set "EMBED_UPSTREAM_API_KEY_NAME="

rem --- Model names ------------------------------------------------------------
rem Optional. Maps the deployment name you type in Right PDF onto the real
rem model id. Leave blank and whatever you type is sent through unchanged, so
rem typing the real model id needs no mapping at all.
rem Example: {"gpt-4o":"qwen3-32b","text-embedding-ada-002":"bge-m3"}
set "MODEL_MAP="

rem --- Answer language ---------------------------------------------------------
rem Right PDF detects the answer language itself with libcld2 and writes it into
rem the prompt as a hard lock. On short Han-only questions CLD2 often says
rem Japanese, and the answer comes back in Japanese. Setting this replaces its
rem choice. The translate feature's own target language is left alone.
rem Leave blank to keep Right PDF's detection.
set "FORCE_ANSWER_LANGUAGE="

rem --- Local -------------------------------------------------------------------
rem Local port for mitmproxy. Change only if something else already uses it.
set "PROXY_PORT=8080"

rem Right PDF Pro executable.
set "RIGHTPDF_EXE=C:\Program Files (x86)\ZEON\Right PDF\Right PDF Pro\bin\RightPDFEditor.exe"

rem Corporate proxy that mitmproxy itself must go through to reach the
rem upstream. Leave blank for a direct connection - an on-prem host on the same
rem network must NOT go through it.
set "UPSTREAM_PROXY="
