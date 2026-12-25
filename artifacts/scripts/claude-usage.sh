#!/usr/bin/env bash

set -u

# Shows the 5-hour and 7-day Claude utilization windows from the newest of:
#   1. the limits Claude Code reports to T3 Code on each response (T3's logs)
#   2. the last good reply from the OAuth usage API (the one `/usage` uses)
# That API answers 429 when polled every minute, so it is called only when the
# newest data is over 10 minutes old, and at most once per 10 minutes.
# The token is only read, never refreshed: Claude Code owns the refresh, and
# rotating it here could log Claude Code out.

account_label=${1:-Claude}
account_symbol=${2:-✳}
creds_file=${CLAUDE_CREDENTIALS_JSON:-$HOME/.claude/.credentials.json}
usage_url=${CLAUDE_USAGE_URL:-https://api.anthropic.com/api/oauth/usage}
t3_logs=${T3_PROVIDER_LOGS:-$HOME/.t3/userdata/logs/provider}
cache_dir=${XDG_CACHE_HOME:-$HOME/.cache}/waybar-claude-usage
api_cache=$cache_dir/api.json
api_attempt=$cache_dir/last-attempt
poll_seconds=600

error_json() {
  jq -cn --arg text "$1" --arg tooltip "$2" --arg account "$account_label" \
    --arg symbol "$account_symbol" '
    {text:("<span size=\"120%\" rise=\"-4.5pt\">" + $symbol + "</span> <span rise=\"-4pt\">" + $text + "</span>"),
     tooltip:($account + ": " + $tooltip),
     class:"error"}'
}

if ! command -v curl >/dev/null || ! command -v jq >/dev/null; then
  error_json "error" "curl or jq is unavailable"
  exit 0
fi

mkdir -p "$cache_dir"
now=$(date +%s)

# Both sources become {at, five_pct, five_reset, week_pct, week_reset}, with
# times in epoch seconds and percentages from 0 to 100.
from_t3() {
  [ -d "$t3_logs" ] || return 0
  find "$t3_logs" -name 'events.*.log*' -mtime -8 -exec \
    grep -hF '"payload":{"type":"rate_limit_event"' {} + 2>/dev/null |
    grep -F '"unifiedWindows":{' | LC_ALL=C sort | tail -n 1 | sed 's/^[^{]*//' |
    jq -c '.event.payload.rate_limit_info.unifiedWindows as $w
      | {at: (.event.payload.written_at // .event.written_at // .written_at
              | sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601),
         five_pct: ($w.five_hour.utilization * 100), five_reset: $w.five_hour.resetsAt,
         week_pct: ($w.seven_day.utilization * 100), week_reset: $w.seven_day.resetsAt}' 2>/dev/null
}

from_api_cache() {
  [ -r "$api_cache" ] && jq -c . "$api_cache" 2>/dev/null
}

newest() {
  { from_api_cache; printf '%s\n' "$t3_data"; } | jq -cs 'max_by(.at) // empty' 2>/dev/null
}

# Sets api_error on failure.
fetch_api() {
  local token expires_ms response status body
  if [ ! -r "$creds_file" ]; then
    api_error="No Claude Code login found at $creds_file"; return 1
  fi
  token=$(jq -r '.claudeAiOauth.accessToken // empty' "$creds_file" 2>/dev/null)
  expires_ms=$(jq -r '.claudeAiOauth.expiresAt // 0' "$creds_file" 2>/dev/null)
  if [ -z "$token" ]; then
    api_error="Claude Code is not logged in"; return 1
  fi
  if [ "${expires_ms:-0}" -le "$((now * 1000))" ]; then
    api_error="Claude login expired. Run claude once to refresh it."; return 1
  fi

  touch "$api_attempt"
  response=$(curl -s --max-time 15 -w '\n%{http_code}' \
    -H @<(printf 'Authorization: Bearer %s\n' "$token") \
    -H "anthropic-beta: oauth-2025-04-20" \
    -H "Accept: application/json" \
    "$usage_url" 2>/dev/null)
  status=${response##*$'\n'}
  body=${response%$'\n'*}
  if [ "$status" != 200 ]; then
    api_error="Usage API returned HTTP $status"
    [ "$status" = 429 ] && api_error="Usage API is rate limited; retrying every 10 minutes"
    return 1
  fi
  if ! jq -ce --argjson at "$now" '
      def epoch: if . == null then null
        else sub("\\.[0-9]+"; "") | sub("\\+00:00$"; "Z") | fromdateiso8601 end;
      select(.five_hour) |
      {at: $at,
       five_pct: .five_hour.utilization, five_reset: (.five_hour.resets_at | epoch),
       week_pct: .seven_day.utilization, week_reset: (.seven_day.resets_at | epoch)}' \
      <<<"$body" >"$api_cache.$$" 2>/dev/null; then
    rm -f "$api_cache.$$"
    api_error="Could not understand the usage API reply"; return 1
  fi
  mv "$api_cache.$$" "$api_cache"
}

api_error=""
t3_data=$(from_t3)
data=$(newest)
data_at=$(jq -r '.at // 0' <<<"${data:-{\}}")
last_attempt=$(stat -c %Y "$api_attempt" 2>/dev/null || echo 0)
if [ $((now - data_at)) -ge "$poll_seconds" ] && [ $((now - last_attempt)) -ge "$poll_seconds" ]; then
  fetch_api && data=$(newest)
fi

if [ -z "$data" ]; then
  error_json "--" "${api_error:-No usage data yet; the usage API is retried every 10 minutes}"
  exit 0
fi

# A window whose reset time has passed has started over at 0%.
data=$(jq -c --argjson now "$now" '
  if (.five_reset // $now) < $now then .five_pct = 0 | .five_reset = null else . end
  | if (.week_reset // $now) < $now then .week_pct = 0 | .week_reset = null else . end' <<<"$data")

five_pct=$(jq -r '.five_pct // empty' <<<"$data")
five_reset=$(jq -r '.five_reset // empty' <<<"$data")
week_pct=$(jq -r '.week_pct // empty' <<<"$data")
week_reset=$(jq -r '.week_reset // empty' <<<"$data")
data_at=$(jq -r '.at' <<<"$data")

five_str="--%"
week_str="--%"
[ -n "$five_pct" ] && five_str="$(printf '%.0f' "$five_pct")%"
[ -n "$week_pct" ] && week_str="$(printf '%.0f' "$week_pct")%"

tooltip_line1="5hr: $five_str"
tooltip_line2="7d: $week_str"
if [ -n "$five_reset" ]; then
  reset_time=$(date -d "@$five_reset" '+%I:%M %p' 2>/dev/null || true)
  [ -n "$reset_time" ] && tooltip_line1="$tooltip_line1 | Resets at $reset_time"
fi
if [ -n "$week_reset" ]; then
  reset_time=$(date -d "@$week_reset" '+%a %I:%M %p' 2>/dev/null || true)
  [ -n "$reset_time" ] && tooltip_line2="$tooltip_line2 | Resets $reset_time"
fi

tooltip="$account_label"$'\n'"$tooltip_line1"$'\n'"$tooltip_line2"$'\n'"As of $(date -d "@$data_at" '+%a %I:%M %p')"

class="normal"
if [ -n "$five_pct" ]; then
  if awk "BEGIN { exit !($five_pct >= 90) }"; then
    class="critical"
  elif awk "BEGIN { exit !($five_pct >= 70) }"; then
    class="warning"
  fi
fi

jq -cn \
  --arg text "<span size=\"120%\" rise=\"-4.5pt\">$account_symbol</span> <span rise=\"-4pt\">$five_str ($week_str)</span>" \
  --arg tooltip "$tooltip" \
  --arg class "$class" \
  '{text:$text,tooltip:$tooltip,class:$class}'
