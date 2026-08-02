#!/usr/bin/env bash
set -u

ES_URL="${ES_URL:-http://elasticsearch:9200}"
ES_USER="${ES_USER:-}"
ES_PASSWORD="${ES_PASSWORD:-}"
INDEX_PREFIX="${INDEX_PREFIX:-pihole-}"
DISK_THRESHOLD="${DISK_THRESHOLD:-90}"
GOTIFY_URL="${GOTIFY_URL:-}"
GOTIFY_APP_TOKEN="${GOTIFY_APP_TOKEN:-}"
ALERT_PRIORITY="${ALERT_PRIORITY:-95}"
CHECK_DATE="${CHECK_DATE:-$(date '+%Y.%m.%d')}"

fail() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

command -v curl >/dev/null 2>&1 || fail "curl is required"
command -v jq >/dev/null 2>&1 || fail "jq is required"
[ -n "$GOTIFY_URL" ] || fail "GOTIFY_URL is not set"
[ -n "$GOTIFY_APP_TOKEN" ] || fail "GOTIFY_APP_TOKEN is not set"
[[ "$DISK_THRESHOLD" =~ ^[0-9]+$ ]] ||
  fail "DISK_THRESHOLD must be an integer"

auth_args=()
if [ -n "$ES_USER" ] || [ -n "$ES_PASSWORD" ]; then
  [ -n "$ES_USER" ] && [ -n "$ES_PASSWORD" ] ||
    fail "ES_USER and ES_PASSWORD must be set together"
  auth_args=(-u "${ES_USER}:${ES_PASSWORD}")
fi

send_alert() {
  local title=$1
  local message=$2
  local payload

  payload=$(jq -n     --arg title "$title"     --arg message "$message"     --argjson priority "$ALERT_PRIORITY"     '{title:$title,message:$message,priority:$priority}')

  curl --silent --show-error --fail     -H "X-Gotify-Key: ${GOTIFY_APP_TOKEN}"     -H 'Content-Type: application/json'     -d "$payload"     "${GOTIFY_URL%/}/message" >/dev/null ||
    fail "Gotify notification failed"
}

problem_found=0
allocation=$(curl --silent --show-error --fail "${auth_args[@]}"   "${ES_URL%/}/_cat/allocation?format=json&h=node,disk.percent") ||
  fail "Elasticsearch allocation request failed"

while IFS=$'\t' read -r node usage; do
  [ -n "$usage" ] || continue
  usage=${usage%%%}
  [[ "$usage" =~ ^[0-9]+$ ]] || continue
  if [ "$usage" -ge "$DISK_THRESHOLD" ]; then
    send_alert "Elasticsearch disk alert"       "Node ${node:-unknown} is at ${usage}% disk usage (threshold: ${DISK_THRESHOLD}%)."
    problem_found=1
  fi
done < <(printf '%s' "$allocation" | jq -r '.[] | [.node, ."disk.percent"] | @tsv')

today_index="${INDEX_PREFIX}${CHECK_DATE}"
http_code=$(curl --silent --show-error --output /dev/null   --write-out '%{http_code}' "${auth_args[@]}"   "${ES_URL%/}/${today_index}") ||
  fail "Elasticsearch index request failed"

if [ "$http_code" != "200" ]; then
  send_alert "Elasticsearch ingestion alert"     "Expected index ${today_index} is unavailable (HTTP ${http_code}). Investigate the ingest and parsing pipeline."
  exit 1
fi

printf 'OK: allocation is below threshold and %s exists\n' "$today_index"
[ "$problem_found" -eq 0 ] || exit 1
