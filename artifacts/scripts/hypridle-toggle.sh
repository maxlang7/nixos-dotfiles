#!/usr/bin/env bash
set -euo pipefail

# Shared by Waybar, Hypridle and Hyprland lid bindings. Keep Hypridle alive.
lid_closed() {
    local state
    for state in /proc/acpi/button/lid/*/state; do
        [[ -r "$state" ]] && [[ $(<"$state") == *closed* ]] && return 0
    done
    return 1
}
is_caffeinated() { systemctl --user --quiet is-active hypridle-caffeine.service; }
caffeinate() {
    systemctl --user start hypridle.service hypridle-caffeine.service
    if lid_closed; then lighting lid-close; fi
}
uncaffeinate() {
    systemctl --user stop hypridle-caffeine.service
    # Re-arm skipped lock/suspend deadlines with a fresh idle interval.
    # Restore saved lighting first, since restarting drops resume callbacks.
    lighting wake
    systemctl --user restart hypridle.service
    if lid_closed; then systemctl suspend; fi
}

refresh_ai_usage() (
    # Coalesce lid-open, resume and unlock callbacks while Wi-Fi reconnects.
    exec 8>"${XDG_RUNTIME_DIR:?}/waybar-ai-refresh.lock"
    flock -n 8 || exit 0
    sleep 4
    pkill -RTMIN+10 -x waybar || true
    pkill -RTMIN+14 -x waybar || true
)

lighting() (
    # Serialize lid and idle callbacks. A saved value belongs to the whole
    # dark interval, so a second reason for darkness cannot overwrite it.
    local action=$1 device value panel
    local state_dir="${XDG_RUNTIME_DIR:?}/hypridle-lighting"
    mkdir -p "$state_dir"
    exec 9>"$state_dir/lock"
    flock 9
    save_brightness() {
        device=$1
        if [[ ! -f "$state_dir/$device" ]]; then
            value=$(brightnessctl -d "$device" get)
            printf '%s\n' "$value" > "$state_dir/$device"
        fi
    }
    restore_brightness() {
        device=$1
        if [[ -f "$state_dir/$device" ]]; then
            value=$(<"$state_dir/$device")
            brightnessctl -d "$device" set "$value" >/dev/null
            unlink "$state_dir/$device"
        fi
    }
    external_panels() {
        hyprctl monitors -j | jq -r '.[] | select(.name | startswith("eDP-") | not) | .name'
    }
    internal_off() {
        while IFS= read -r panel; do
            [[ -n "$panel" ]] && hyprctl eval "hl.dispatch(hl.dsp.dpms({action='off', monitor='$panel'}))" >/dev/null
        done < <(hyprctl monitors all -j | jq -r '.[] | select(.name | startswith("eDP-")) | .name')
    }
    case "$action" in
        dim)
            if ! lid_closed; then
                save_brightness intel_backlight
                brightnessctl -d intel_backlight set 50%- >/dev/null
            fi ;;
        lid-close)
            # Let logind suspend an undocked laptop with the panel available
            # for Hyprlock's first frame. Only blank it if staying awake.
            lid_closed || exit 0
            if ! is_caffeinated && [[ -z $(external_panels) ]]; then
                exit 0
            fi
            # Prevent compositor input wake from relighting a closed panel.
            hyprctl eval 'hl.config({misc={key_press_enables_dpms=false}})' >/dev/null
            hyprctl eval 'hl.config({misc={mouse_move_enables_dpms=false}})' >/dev/null
            internal_off ;;
        display-off) hyprctl eval 'hl.dispatch(hl.dsp.dpms({action="off"}))' >/dev/null ;;
        restore-screen)
            if ! lid_closed; then restore_brightness intel_backlight; fi ;;
        wake|lid-open)
            if lid_closed; then
                # Background resumes can repeat before the lid opens. Avoid
                # power-cycling eDP while the session is locked.
                while IFS= read -r panel; do
                    hyprctl eval "hl.dispatch(hl.dsp.dpms({action='on', monitor='$panel'}))" >/dev/null
                done < <(external_panels)
            else
                hyprctl eval 'hl.dispatch(hl.dsp.dpms({action="on"}))' >/dev/null
                hyprctl eval 'hl.config({misc={key_press_enables_dpms=true}})' >/dev/null
                hyprctl eval 'hl.config({misc={mouse_move_enables_dpms=true}})' >/dev/null
                restore_brightness intel_backlight
            fi
            # Release the lighting lock before waiting for Wi-Fi.
            flock -u 9
            refresh_ai_usage ;;
        *) return 2 ;;
    esac
)

status_json() {
    if ! systemctl --user --quiet is-active hypridle.service; then
        echo '{"text":"!","tooltip":"Hypridle is not running; idle handling unavailable","class":"error"}'
    elif is_caffeinated; then
        echo '{"text":"󰅶","tooltip":"Caffeinated: screen sleeps; work continues with lid closed. Click for normal idle.","class":"disabled"}'
    else
        echo '{"text":"󰒲","tooltip":"Normal idle: lock at 3 min, screen off at 5.5 min, suspend at 8 min 20 sec. Click to caffeinate.","class":"enabled"}'
    fi
}
case "${1:-status}" in
    session-start)
        # This session does not start graphical-session.target. Import the
        # compositor environment before starting the systemd-managed daemon.
        systemctl --user import-environment WAYLAND_DISPLAY HYPRLAND_INSTANCE_SIGNATURE DISPLAY
        brightnessctl -d chromeos::kbd_backlight set 0 >/dev/null
        systemctl --user start hypridle.service
        pkill -RTMIN+9 -x waybar || true
        exit ;;
    # Old installed listeners remain harmless until the next rebuild.
    keyboard-off|restore-keyboard) exit ;;
    toggle) if is_caffeinated; then uncaffeinate; else caffeinate; fi ;;
    caffeinate) caffeinate ;;
    uncaffeinate) uncaffeinate ;;
    idle-lock)
        if ! is_caffeinated; then loginctl lock-session; fi
        exit ;;
    idle-suspend)
        if ! is_caffeinated; then systemctl suspend; fi
        exit ;;
    # Compatibility for the old installed timer until the next activation.
    schedule) ;;
    refresh-ai-usage) refresh_ai_usage; exit ;;
    dim|display-off|restore-screen|wake|lid-open)
        lighting "$1"; exit ;;
    lid-close)
        # Also darken docked normal-mode sessions, where logind ignores the lid.
        lighting lid-close; exit ;;
    status) ;;
    *) exit 2 ;;
esac
status_json
