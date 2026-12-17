#!/usr/bin/env bash
# Sets up the Edgegap side of the Nakama plugin through the Edgegap API:
#   registry (idempotent) -> short-lived credentials -> docker push -> app (idempotent) -> app version.
# Reads EDGEGAP_API_TOKEN (keep the "token " prefix). Prints the values for local.yml at the end.
#
# Usage: IMAGE=my-game-server:latest ./scripts/edgegap-setup.sh
#   IMAGE              local Docker image of your game server (optional: without it only the app is created)
#   EDGEGAP_APP        application name (default: nakama)
#   EDGEGAP_PORT_NAME  port name sent to game clients (default: game)
#   EDGEGAP_PORT       UDP port of the game server (default: 7777)
#   EDGEGAP_VERSION    version name and image tag (default: UTC timestamp YYYYMMDD-HHMM)
set -euo pipefail

: "${EDGEGAP_API_TOKEN:?Set EDGEGAP_API_TOKEN (the value starts with 'token ')}"
API="${EDGEGAP_API_URL:-https://api.edgegap.com}"
APP="${EDGEGAP_APP:-nakama}"
PORT_NAME="${EDGEGAP_PORT_NAME:-game}"
PORT="${EDGEGAP_PORT:-7777}"
VERSION="${EDGEGAP_VERSION:-$(date -u +%Y%m%d-%H%M)}"
IMAGE="${IMAGE:-}"
ICON="iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="

api() { # method path [body]
  local m="$1" p="$2" b="${3:-}"
  if [ -n "$b" ]; then
    curl -sS -X "$m" "$API$p" -H "Authorization: $EDGEGAP_API_TOKEN" -H "Content-Type: application/json" -d "$b" -w '\n%{http_code}'
  else
    curl -sS -X "$m" "$API$p" -H "Authorization: $EDGEGAP_API_TOKEN" -w '\n%{http_code}'
  fi
}
field() { sed -n "s/.*\"$1\" *: *\"\([^\"]*\)\".*/\1/p" | head -n1; }

# 1. Registry (POST is idempotent, no body)
out=$(api POST /v3/container-registry); code=${out##*$'\n'}; body=${out%$'\n'*}
[[ "$code" == 2* ]] || { echo "Registry failed: HTTP $code $body" >&2; exit 1; }
REG_HOST=$(echo "$body" | field registry_host); REG_PROJECT=$(echo "$body" | field project)
echo "Registry: $REG_HOST/$REG_PROJECT"

# 2. App (409 = already exists)
out=$(api POST /v1/app "{\"name\":\"$APP\",\"is_active\":true,\"image\":\"$ICON\"}"); code=${out##*$'\n'}
[[ "$code" == 2* || "$code" == 409 ]] || { echo "App failed: HTTP $code ${out%$'\n'*}" >&2; exit 1; }
echo "App: $APP"

if [ -n "$IMAGE" ]; then
  # 3. Short-lived credentials, deleted when the script exits
  out=$(api POST /v3/container-registry/short-lived-credentials '{"label":"nakama-plugin-setup"}'); code=${out##*$'\n'}; body=${out%$'\n'*}
  [[ "$code" == 2* ]] || { echo "Credentials failed: HTTP $code" >&2; exit 1; }
  CRED_ID=$(echo "$body" | field id); CRED_USER=$(echo "$body" | field username); CRED_SECRET=$(echo "$body" | field secret)
  cleanup() { api DELETE "/v3/container-registry/short-lived-credentials/$CRED_ID" >/dev/null || true; docker logout "$REG_HOST" >/dev/null 2>&1 || true; }
  trap cleanup EXIT
  echo "$CRED_SECRET" | docker login "$REG_HOST" --username "$CRED_USER" --password-stdin

  # 4. Push
  REMOTE="$REG_HOST/$REG_PROJECT/$APP:$VERSION"
  docker tag "$IMAGE" "$REMOTE"
  docker push "$REMOTE"

  # 5. App version (pulls with the organization's registry profile)
  out=$(api POST "/v1/app/$APP/version" "{\"name\":\"$VERSION\",\"is_active\":true,\"docker_repository\":\"$REG_HOST\",\"registry_profile\":\"Edgegap\",\"docker_image\":\"$REG_PROJECT/$APP\",\"docker_tag\":\"$VERSION\",\"req_cpu\":1024,\"req_memory\":1024,\"req_video\":0,\"ports\":[{\"port\":$PORT,\"protocol\":\"UDP\",\"to_check\":false,\"tls_upgrade\":false,\"name\":\"$PORT_NAME\"}]}"); code=${out##*$'\n'}
  [[ "$code" == 2* ]] || { echo "Version failed: HTTP $code ${out%$'\n'*}" >&2; exit 1; }
  echo "Version: $VERSION"
fi

cat <<OUT

Add to the runtime.env of your local.yml (or your Nakama environment):
  EDGEGAP_APPLICATION=$APP
  EDGEGAP_PORT_NAME=$PORT_NAME
  INITIAL_EDGEGAP_VERSION=${IMAGE:+$VERSION}
EDGEGAP_API_TOKEN stays in your environment.
OUT
