# Sets up the Edgegap side of the Nakama plugin through the Edgegap API:
#   registry (idempotent) -> short-lived credentials -> docker push -> app (idempotent) -> app version.
# Reads EDGEGAP_API_TOKEN (keep the "token " prefix). Prints the values for local.yml at the end.
#
# Usage: .\scripts\edgegap-setup.ps1 -Image my-game-server:latest
param(
  [string]$Image = $env:IMAGE,                                   # local Docker image of your game server (optional)
  [string]$App = $(if ($env:EDGEGAP_APP) { $env:EDGEGAP_APP } else { 'nakama' }),
  [string]$PortName = $(if ($env:EDGEGAP_PORT_NAME) { $env:EDGEGAP_PORT_NAME } else { 'game' }),
  [int]$Port = $(if ($env:EDGEGAP_PORT) { [int]$env:EDGEGAP_PORT } else { 7777 }),   # UDP
  [string]$Version = $(if ($env:EDGEGAP_VERSION) { $env:EDGEGAP_VERSION } else { (Get-Date).ToUniversalTime().ToString('yyyyMMdd-HHmm') })
)
$ErrorActionPreference = 'Stop'
if (-not $env:EDGEGAP_API_TOKEN) { throw "Set EDGEGAP_API_TOKEN (the value starts with 'token ')" }
$Api = if ($env:EDGEGAP_API_URL) { $env:EDGEGAP_API_URL } else { 'https://api.edgegap.com' }
$H = @{ Authorization = $env:EDGEGAP_API_TOKEN }
$Icon = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=='

function Call($Method, $Path, $Body) {
  $p = @{ Method = $Method; Uri = "$Api$Path"; Headers = $H }
  if ($Body) { $p.Body = ($Body | ConvertTo-Json -Depth 6); $p.ContentType = 'application/json' }
  Invoke-RestMethod @p
}

$reg = Call POST '/v3/container-registry' $null
Write-Host "Registry: $($reg.registry_host)/$($reg.project)"

try { Call POST '/v1/app' @{ name = $App; is_active = $true; image = $Icon } | Out-Null }
catch { if ($_.Exception.Response.StatusCode.value__ -ne 409) { throw } }
Write-Host "App: $App"

if ($Image) {
  $cred = Call POST '/v3/container-registry/short-lived-credentials' @{ label = 'nakama-plugin-setup' }
  try {
    $cred.secret | docker login $reg.registry_host --username $cred.username --password-stdin
    if ($LASTEXITCODE) { throw 'docker login failed' }
    $remote = "$($reg.registry_host)/$($reg.project)/${App}:$Version"
    docker tag $Image $remote; if ($LASTEXITCODE) { throw 'docker tag failed' }
    docker push $remote; if ($LASTEXITCODE) { throw 'docker push failed' }
  } finally {
    try { Call DELETE "/v3/container-registry/short-lived-credentials/$($cred.id)" $null | Out-Null } catch {}
    docker logout $reg.registry_host | Out-Null
  }
  Call POST "/v1/app/$App/version" @{
    name = $Version; is_active = $true; docker_repository = $reg.registry_host; registry_profile = 'Edgegap'
    docker_image = "$($reg.project)/$App"; docker_tag = $Version; req_cpu = 1024; req_memory = 1024; req_video = 0
    ports = @(@{ port = $Port; protocol = 'UDP'; to_check = $false; tls_upgrade = $false; name = $PortName })
  } | Out-Null
  Write-Host "Version: $Version"
}

Write-Host "`nAdd to the runtime.env of your local.yml (or your Nakama environment):"
Write-Host "  EDGEGAP_APPLICATION=$App"
Write-Host "  EDGEGAP_PORT_NAME=$PortName"
if ($Image) { Write-Host "  INITIAL_EDGEGAP_VERSION=$Version" }
Write-Host 'EDGEGAP_API_TOKEN stays in your environment.'
