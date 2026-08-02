#!/usr/bin/env bash
set -u

ES_URL="${ES_URL:-http://elasticsearch:9200}"
ES_USER="${ES_USER:-}"
ES_PASSWORD="${ES_PASSWORD:-}"
GOTIFY_URL="${GOTIFY_URL:-}"
GOTIFY_APP_TOKEN="${GOTIFY_APP_TOKEN:-}"
ALERT_PRIORITY="${ALERT_PRIORITY:-5}"
CHECK_DATE="${CHECK_DATE:-$(date '+%Y.%m.%d')}"
ERROR_INDEX="${ERROR_INDEX:-error-${CHECK_DATE}}"

log() {
  printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"
}

fail() {
  log "ERROR: $*" >&2
  exit 1
}

command -v curl >/dev/null 2>&1 || fail "curl is required"
command -v jq >/dev/null 2>&1 || fail "jq is required"
[ -n "$GOTIFY_URL" ] || fail "GOTIFY_URL is not set"
[ -n "$GOTIFY_APP_TOKEN" ] || fail "GOTIFY_APP_TOKEN is not set"

auth_args=()
if [ -n "$ES_USER" ] || [ -n "$ES_PASSWORD" ]; then
  [ -n "$ES_USER" ] && [ -n "$ES_PASSWORD" ] ||
    fail "ES_USER and ES_PASSWORD must be set together"
  auth_args=(-u "${ES_USER}:${ES_PASSWORD}")
fi

response=$(curl --silent --show-error --write-out '\n%{http_code}'   "${auth_args[@]}"   -H 'Content-Type: application/json'   -X GET   -d '{"query":{"match_all":{}}}'   "${ES_URL%/}/${ERROR_INDEX}/_count") || fail "Elasticsearch request failed"

http_code=$(printf '%s\n' "$response" | tail -n 1)
body=$(printf '%s\n' "$response" | sed '$d')

if [ "$http_code" = "404" ]; then
  log "OK: ${ERROR_INDEX} does not exist; no parser errors were indexed"
  exit 0
fi

[ "$http_code" = "200" ] ||
  fail "Elasticsearch returned HTTP ${http_code}: ${body}"

count=$(printf '%s' "$body" | jq -er '.count') ||
  fail "Elasticsearch returned an invalid count response"

if [ "$count" -eq 0 ]; then
  log "OK: ${ERROR_INDEX} contains no parser errors"
  exit 0
fi

payload=$(jq -n   --arg title "Pi-hole parsing errors"   --arg message "Found ${count} document(s) in ${ERROR_INDEX}. Parsing failures need investigation."   --argjson priority "$ALERT_PRIORITY"   '{title:$title,message:$message,priority:$priority}')

curl --silent --show-error --fail   -H "X-Gotify-Key: ${GOTIFY_APP_TOKEN}"   -H 'Content-Type: application/json'   -d "$payload"   "${GOTIFY_URL%/}/message" >/dev/null ||
  fail "Gotify notification failed"

log "ALERT: found ${count} parser error document(s) in ${ERROR_INDEX}"
exit 1
