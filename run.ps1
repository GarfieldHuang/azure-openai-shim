<#
.SYNOPSIS
    Start the shim, optionally with a public tunnel in front of it.

.EXAMPLE
    .\run.ps1                  # local only, http://127.0.0.1:9000
    .\run.ps1 -Tunnel ngrok    # also opens an ngrok tunnel
    .\run.ps1 -Tunnel cloudflare
#>
param(
    [ValidateSet('none', 'ngrok', 'cloudflare')]
    [string]$Tunnel = 'none'
)

$ErrorActionPreference = 'Stop'
Set-Location $PSScriptRoot

if (-not (Test-Path .env)) {
    Write-Host "No .env found. Copying .env.example -> .env" -ForegroundColor Yellow
    Copy-Item .env.example .env
    $key = 'sk-local-' + -join ((1..48) | ForEach-Object { '0123456789abcdef'[(Get-Random -Max 16)] })
    (Get-Content .env) -replace '^API_KEYS=$', "API_KEYS=$key" | Set-Content .env
    Write-Host "Generated an API key: $key" -ForegroundColor Green
    Write-Host "Edit .env if you need a different upstream, then re-run." -ForegroundColor Yellow
}

$port = (Select-String -Path .env -Pattern '^PORT=(\d+)').Matches.Groups[1].Value
if (-not $port) { $port = '9000' }

switch ($Tunnel) {
    'ngrok' {
        Write-Host "Starting ngrok on port $port ..." -ForegroundColor Cyan
        Start-Process ngrok -ArgumentList @(
            'http', $port,
            '--request-header-add', 'ngrok-skip-browser-warning:true'
        )
    }
    'cloudflare' {
        Write-Host "Starting cloudflared on port $port ..." -ForegroundColor Cyan
        Start-Process cloudflared -ArgumentList @('tunnel', '--url', "http://localhost:$port")
    }
}

uv run uvicorn main:app --host 127.0.0.1 --port $port
