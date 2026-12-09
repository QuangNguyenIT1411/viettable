# Starts the local AWS rehearsal end to end. Requires: Docker Desktop, image viettable-aws:local
# (docker build -f Dockerfile.aws -t viettable-aws:local . in SelfRestaurant-master).
# Local only: no AWS call, no Supabase/Vercel access.
[CmdletBinding()]
param([switch]$Reset)
$ErrorActionPreference = 'Stop'
Set-Location $PSScriptRoot
function Invoke-Compose { docker compose @args; if ($LASTEXITCODE -ne 0) { throw "docker compose $args failed" } }

if ($Reset) { docker compose --profile migrate down -v --remove-orphans }
& (Join-Path $PSScriptRoot 'new-local-secrets.ps1')

Invoke-Compose up -d postgres redis s3
Start-Sleep -Seconds 10

# Sample dish images under canonical-v1/images/ (same layout as the AWS bucket).
$images = Resolve-Path (Join-Path $PSScriptRoot '..\..\SelfRestaurant-master\src\Gateway\SelfRestaurant.Gateway.Api\wwwroot\images')
$count = 0
foreach ($file in Get-ChildItem -File -Recurse $images) {
    $key = 'canonical-v1/images/' + $file.FullName.Substring($images.Path.Length + 1).Replace('\', '/')
    Invoke-WebRequest -Method Put -Uri "http://127.0.0.1:9090/viettable-media/$key" -InFile $file.FullName | Out-Null
    $count++
}
Write-Output "Uploaded $count sample images to local S3."

# One-off migration + Demo seed, stopped once the host is listening.
Invoke-Compose --profile migrate up -d migrate
$deadline = (Get-Date).AddMinutes(5)
do {
    Start-Sleep -Seconds 5
    $log = docker compose logs migrate 2>&1 | Out-String
    if ($log -match 'Unhandled exception|Exception:') { Write-Output $log; throw 'Migration job failed.' }
} until ($log -match 'phase=listener-ready' -or (Get-Date) -gt $deadline)
if ($log -notmatch 'phase=listener-ready') { throw 'Migration job did not become ready in 5 minutes.' }
Invoke-Compose --profile migrate rm -sf migrate
Write-Output 'Migrations + Demo seed applied.'

# Staff accounts (passwords in .secrets/staff-passwords.txt, never printed).
Get-Content (Join-Path $PSScriptRoot '.secrets\staff.sql') -Raw |
    docker compose exec -T postgres psql -v ON_ERROR_STOP=1 -U viettable -d viettable -q
if ($LASTEXITCODE -ne 0) { throw 'Staff seed failed.' }

Invoke-Compose up -d app1 app2 lb
$deadline = (Get-Date).AddMinutes(5)
do {
    Start-Sleep -Seconds 5
    $ready = (docker compose logs app1 app2 2>&1 | Select-String 'phase=listener-ready').Count
} until ($ready -ge 2 -or (Get-Date) -gt $deadline)
if ($ready -lt 2) { throw 'Both app instances did not start.' }
Write-Output 'Ready: https://localhost:8443 (self-signed certificate).'
