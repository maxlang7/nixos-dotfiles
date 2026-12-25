#!/usr/bin/env bash

set -u

# Reads the Claude Code OAuth login (the same one `/usage` uses) and shows the
# 5-hour and 7-day utilization windows. The token is only read, never refreshed:
# Claude Code owns the refresh, and rotating it here could log Claude Code out.

account_label=${1:-Claude}
account_symbol=${2:-✳}
creds_file=${CLAUDE_CREDENTIALS_JSON:-$HOME/.claude/.credentials.json}
usage_url=${CLAUDE_USAGE_URL:-https://api.anthropic.com/api/oauth/usage}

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

if [ ! -r "$creds_file" ]; then
  error_json "no key" "No Claude Code login found at $creds_file"
  exit 0
fi

token=$(jq -r '.claudeAiOauth.accessToken // empty' "$creds_file" 2>/dev/null)
expires_ms=$(jq -r '.claudeAiOauth.expiresAt // 0' "$creds_file" 2>/dev/null)
now_ms=$(( $(date +%s) * 1000 ))

if [ -z "$token" ]; then
  error_json "no key" "Claude Code is not logged in"
  exit 0
fi

if [ "${expires_ms:-0}" -le "$now_ms" ]; then
  error_json "expired" "Claude login expired. Run claude once to refresh it."
  exit 0
fi

response=$(curl -sf --max-time 15 \
  -H "Authorization: Bearer ${token}" \
  -H "anthropic-beta: oauth-2025-04-20" \
  -H "Accept: application/json" \
  "$usage_url" 2>/dev/null)

if [ -z "$response" ] || ! jq -e '.five_hour' >/dev/null 2>&1 <<<"$response"; then
  error_json "error" "Could not read Claude usage limits"
  exit 0
fi

five_pct=$(jq -r '.five_hour.utilization // empty' <<<"$response")
five_reset=$(jq -r '.five_hour.resets_at // empty' <<<"$response")
week_pct=$(jq -r '.seven_day.utilization // empty' <<<"$response")
week_reset=$(jq -r '.seven_day.resets_at // empty' <<<"$response")

five_str="--%"
week_str="--%"
[ -n "$five_pct" ] && five_str="$(printf '%.0f' "$five_pct")%"
[ -n "$week_pct" ] && week_str="$(printf '%.0f' "$week_pct")%"

tooltip_line1="5hr: $five_str"
tooltip_line2="7d: $week_str"
if [ -n "$five_reset" ]; then
  reset_time=$(date -d "$five_reset" '+%I:%M %p' 2>/dev/null || true)
  [ -n "$reset_time" ] && tooltip_line1="$tooltip_line1 | Resets at $reset_time"
fi
if [ -n "$week_reset" ]; then
  reset_time=$(date -d "$week_reset" '+%a %I:%M %p' 2>/dev/null || true)
  [ -n "$reset_time" ] && tooltip_line2="$tooltip_line2 | Resets $reset_time"
fi

tooltip="$account_label"$'\n'"$tooltip_line1"$'\n'"$tooltip_line2"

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
