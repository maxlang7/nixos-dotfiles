#!/usr/bin/env bash
# The terminal worker owns the lock, not Ghostty's short-lived launcher.
set -u

state_dir="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/waybar-nixos-rebuild"
state_file="$state_dir/state"
lock_file="$state_dir/worker.lock"
log_link="$state_dir/latest.log"
previous_file="$state_dir/previous-special"
workspace="special:nixos-rebuild"
script=$(readlink -f "$0")
mkdir -p "$state_dir"

is_active() {
    ! flock -n "$lock_file" true
}

# Print "done total" for the derivations in the current log.
build_counts() {
    [[ -r "$log_link" ]] || { printf '0 0\n'; return; }
    awk '/^these [0-9]+ derivations will be built/ { total += $2 }
         /^this derivation will be built/ { total += 1 }
         /^building .\/nix\/store/ { started += 1 }
         END { print started + 0, total + 0 }' "$log_link"
}

progress() {
    local started total seconds phase
    read -r started total < <(build_counts)
    seconds=$(( $(date +%s) - $(stat -Lc %W "$log_link" 2>/dev/null || date +%s) ))
    if grep -q '/bin/switch-to-configuration switch' "$log_link" 2>/dev/null; then
        phase="Activating the new system"
    elif (( total > 0 )); then
        phase="Building $started of $total"
    else
        phase="Evaluating"
    fi
    printf '%s · %dm %02ds' "$phase" $(( seconds / 60 )) $(( seconds % 60 ))
}

status() {
    local frame="${1:-0}" state="idle" text="󱄅" tooltip
    local frames=( '⠋' '⠙' '⠹' '⠸' '⠼' '⠴' '⠦' '⠧' '⠇' '⠏' )
    [[ -r "$state_file" ]] && IFS= read -r state < "$state_file"
    if is_active; then
        text="${frames[frame % ${#frames[@]}]}"
        if [[ "$state" == authenticating ]]; then
            tooltip="Waiting for your fingerprint"
        else
            state="running"
            # Reading the log is slower than one spinner frame, so do it about once a second.
            if (( frame % 10 == 0 )) || [[ -z "${progress_text:-}" ]]; then progress_text=$(progress); fi
            tooltip="$progress_text"
        fi
        tooltip+=$'\nMiddle-click: show or hide the terminal'
    else
        progress_text=""
        if [[ "$state" == failed ]]; then
            tooltip=$'The last rebuild failed\nMiddle-click: show what went wrong\nLeft-click: try again'
        else
            state="idle"
            tooltip=$'Left-click: rebuild\nRight-click: update flake and rebuild\nMiddle-click: show the last log'
        fi
    fi
    jq -cn --arg text "$text" --arg tooltip "$tooltip" --arg class "$state" \
        '{text:$text,tooltip:$tooltip,class:$class}'
}

watch_status() {
    local frame=0
    while :; do
        status "$frame" || return
        frame=$(( (frame + 1) % 10 ))
        if is_active; then sleep 0.12; else sleep 1; fi
    done
}

release_lock() {
    printf '%s\n' "${1:-idle}" > "$state_file"
    flock -u 9
    exec 9>&-
}

draw_header() {
    local mode="${1:-switch}" columns pad line label="REBUILD SYSTEM"
    [[ "$mode" == update ]] && label="UPDATE + REBUILD"
    columns=$(tput cols 2>/dev/null || printf '50')
    # Center the logo and labels using the actual terminal width.
    printf '\033[2J\033[H'
    while IFS= read -r line; do
        pad=$(( (columns - 40) / 2 ))
        (( pad < 0 )) && pad=0
        printf '%*s\033[38;2;126;186;228m%s\033[0m\n' "$pad" '' "$line"
    done <<'LOGO'
          ▗▄▄▄       ▗▄▄▄▄    ▄▄▄▖
          ▜███▙       ▜███▙  ▟███▛
           ▜███▙       ▜███▙▟███▛
            ▜███▙       ▜██████▛
     ▟█████████████████▙ ▜████▛     ▟▙
    ▟███████████████████▙ ▜███▙    ▟██▙
           ▄▄▄▄▖           ▜███▙  ▟███▛
          ▟███▛             ▜██▛ ▟███▛
         ▟███▛               ▜▛ ▟███▛
▟███████████▛                  ▟██████████▙
▜██████████▛                  ▟███████████▛
      ▟███▛ ▟▙               ▟███▛
     ▟███▛ ▟██▙             ▟███▛
    ▟███▛  ▜███▙           ▝▀▀▀▀
    ▜██▛    ▜███▙ ▜██████████████████▛
     ▜▛     ▟████▙ ▜████████████████▛
           ▟██████▙       ▜███▙
          ▟███▛▜███▙       ▜███▙
         ▟███▛  ▜███▙       ▜███▙
         ▝▀▀▀    ▀▀▀▀▘       ▀▀▀▘
LOGO
    printf '\n'
    for line in "N I X O S   /   A R A G O R N" "$label"; do
        pad=$(( (columns - ${#line}) / 2 ))
        (( pad < 0 )) && pad=0
        printf '%*s\033[1m%s\033[0m\n' "$pad" '' "$line"
    done
    line='Touch the fingerprint reader'
    pad=$(( (columns - ${#line}) / 2 ))
    (( pad < 0 )) && pad=0
    printf '%*s\033[38;2;146;131;116m%s\033[0m\n' "$pad" '' "$line"
}

worker() {
    local mode="${1:-switch}" result=0 authenticated=0 log_file
    exec 9>"$lock_file"
    # Allow a concurrent status probe to release its momentary lock.
    if ! flock -w 0.1 9; then
        notify-send "NixOS rebuild" "A rebuild or fingerprint check is already running." || true
        return 0
    fi
    trap release_lock EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    trap 'exit 129' HUP
    umask 077
    log_file=$(mktemp "$state_dir/rebuild-XXXXXXXX.log")
    printf 'authenticating\n' > "$state_file"
    draw_header "$mode"
    # Authenticate in this terminal, then reuse its sudo timestamp without prompts.
    if sudo -v; then
        authenticated=1
        ln -sfn "$log_file" "$log_link"
        printf 'running\n' > "$state_file"
        # Get out of the way as soon as the fingerprint is accepted.
        hide_terminal
        # Capture writable T3 preferences as the desktop user, before Nix reads
        # the flake. An activation hook would be too late for this generation.
        printf '\nSaving T3 settings to the Nix repository...\n'
        python3 /etc/nixos/artifacts/scripts/t3-settings-sync.py sync --if-present 2>&1 | tee -a "$log_file"
        result=${PIPESTATUS[0]}
        if (( result != 0 )); then
            printf 'T3 settings snapshot failed; rebuild stopped.\n' >&2
        elif [[ "$mode" == update ]]; then
            sudo -n bash -c 'nix flake update --flake /etc/nixos && nixos-rebuild switch --impure --max-jobs 1 --keep-going --flake /etc/nixos#Aragorn' 2>&1 | tee -a "$log_file"
            result=${PIPESTATUS[0]}
        else
            sudo -n nixos-rebuild switch --impure --max-jobs 1 --keep-going --flake /etc/nixos#Aragorn 2>&1 | tee -a "$log_file"
            result=${PIPESTATUS[0]}
        fi
    else
        result=$?
    fi
    # Release before waiting for Enter: leaving the output open is not a build.
    if (( result != 0 && authenticated )); then release_lock failed; else release_lock; fi
    trap - EXIT INT TERM HUP
    if (( result == 0 )); then
        printf '\nRebuild completed successfully.\n'
        notify-send "NixOS rebuild" "Rebuild completed successfully." || true
        # Close by itself unless you are watching. The log stays available.
        [[ "$(visible_special)" == "$workspace" ]] || return 0
    else
        printf '\nRebuild did not complete, exit code %s. See output above.\n' "$result"
        notify-send "NixOS rebuild" "Rebuild failed. Middle-click the NixOS icon to see why." || true
        (
            prompt="A Waybar NixOS rebuild failed on Aragorn. Debug the failure using the local log at $log_file. Mode: $mode; exit code: $result; time: $(date -Is). The launcher is /etc/nixos/artifacts/scripts/nixos-rebuild-waybar.sh. Authentication failures may have no captured output. Follow the user's NixOS activation rules; do not activate a rebuild without explicit approval. This automatic handoff uses gpt-6.1-terra medium, configured 2026-12-14. Remind Max to update the configured model when newer models come out, and mention that configuration date."
            if ! t3 thread start /home/maxlang "$prompt" --title "Debug failed Aragorn rebuild $(date +%F)" --provider codex --model gpt-6.1-terra --option reasoningEffort=medium > "$log_file.thread" 2>&1; then
                notify-send "NixOS rebuild" "Could not start the T3 debug thread. Details: $log_file.thread" || true
            fi
        ) </dev/null >/dev/null 2>&1 &
    fi
    printf '\nPress Enter to close.'
    read -r _ || true
    return "$result"
}

# The terminal lives in its own scratchpad, like SUPER+K, so it fills the screen
# and can be tucked away without stopping the build.
visible_special() {
    hyprctl monitors -j | jq -r 'map(select(.focused))[0].specialWorkspace.name // ""'
}

toggle_special() {
    hyprctl dispatch "hl.dsp.workspace.toggle_special(\"$1\")" >/dev/null
}

terminal_address() {
    hyprctl clients -j | jq -r --arg workspace "$workspace" \
        '[.[] | select(.title == "NixOS-rebuild" and .workspace.name == $workspace)][0].address // empty'
}

# Remember which scratchpad was open, so hiding the terminal can bring it back.
remember_special() {
    local current
    current=$(visible_special)
    [[ "$current" == "$workspace" ]] || printf '%s\n' "$current" > "$previous_file"
}

hide_terminal() {
    local previous=""
    [[ "$(visible_special)" == "$workspace" ]] || return 0
    [[ -r "$previous_file" ]] && IFS= read -r previous < "$previous_file"
    if [[ -n "$previous" ]]; then
        # Opening another scratchpad replaces the visible one.
        toggle_special "${previous#special:}"
    else
        toggle_special nixos-rebuild
    fi
}

open_terminal() {
    local command
    remember_special
    printf -v command '%q ' ghostty --title=NixOS-rebuild --confirm-close-surface=false -e "$@"
    hyprctl eval "hl.exec_cmd($(jq -n --arg command "$command" '$command'), {workspace=\"$workspace\"})" >/dev/null
}

close_terminal() {
    local address
    address=$(terminal_address)
    [[ -n "$address" ]] || return 0
    hyprctl dispatch "hl.dsp.window.close({window=\"address:$address\"})" >/dev/null
    for _ in {1..20}; do
        [[ -n "$(terminal_address)" ]] || return 0
        sleep 0.05
    done
}

show_terminal() {
    if [[ "$(visible_special)" == "$workspace" ]]; then
        hide_terminal
    elif [[ -n "$(terminal_address)" ]]; then
        remember_special
        toggle_special nixos-rebuild
    elif [[ -r "$log_link" ]]; then
        open_terminal less -R +G "$(readlink -f "$log_link")"
    else
        notify-send "NixOS rebuild" "There is no rebuild log yet." || true
        return 0
    fi
    # Seeing a failure clears the red icon.
    if ! is_active; then printf 'idle\n' > "$state_file"; fi
}

start() {
    local mode="${1:-switch}"
    if is_active; then
        notify-send "NixOS rebuild" "A rebuild is already running. Middle-click the icon to see it." || true
        return 0
    fi
    # A finished run may still be waiting for Enter in the same scratchpad.
    hide_terminal
    close_terminal
    open_terminal "$script" worker "$mode"
}

case "${1:-status}" in
    status) status ;;
    watch) watch_status ;;
    start) start switch ;;
    update) start update ;;
    show) show_terminal ;;
    worker) worker "${2:-switch}" ;;
    preview) draw_header "${2:-switch}"; read -r _ ;;
    *) printf 'Usage: %s [status|watch|start|update|show|worker]\n' "$0" >&2; exit 2 ;;
esac
