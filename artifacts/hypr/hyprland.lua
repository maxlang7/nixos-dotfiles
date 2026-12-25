-- Aragorn desktop configuration.

hl.monitor({ output = "eDP-1", mode = "2880x1920@60", position = "0x0", scale = 2 })
hl.monitor({ output = "", mode = "preferred", position = "auto", scale = "auto" })
hl.env("HYPRCURSOR_THEME", "Bibata-Original-Ice")
hl.env("HYPRCURSOR_SIZE", "24")

hl.config({
    general = {
        gaps_in = 0,
        gaps_out = 0,
        border_size = 1,
        ["col.active_border"] = "rgb(fbf1c7)",
        ["col.inactive_border"] = "rgb(282828)",
        resize_on_border = false,
        allow_tearing = false,
        layout = "dwindle",
    },
    decoration = {
        rounding = 10,
        active_opacity = 1.0,
        inactive_opacity = 1.0,
        shadow = {
            enabled = false,
            range = 4,
            render_power = 3,
            color = "rgba(1a1a1aee)",
        },
        blur = {
            enabled = false,
            size = 3,
            passes = 1,
            vibrancy = 0.1696,
        },
    },
    animations = {
        enabled = true,
    },
    dwindle = {
        preserve_split = true,
    },
    master = {
        new_status = "master",
    },
    render = {
        cm_enabled = false,
    },
    misc = {
        enable_anr_dialog = false,
        force_default_wallpaper = 0,
        disable_hyprland_logo = true,
        key_press_enables_dpms = true,
        mouse_move_enables_dpms = true,
        allow_session_lock_restore = true,
    },
    input = {
        kb_layout = "us",
        kb_variant = ",qwerty",
        kb_options = "compose:alt",
        follow_mouse = 1,
        sensitivity = 0.3,
        touchpad = {
            natural_scroll = false,
            tap_button_map = "lrm",
        },
    },
    xwayland = {
        force_zero_scaling = true,
    },
})
hl.gesture({ fingers = 3, direction = "horizontal", action = "workspace" })

hl.curve("easeOutQuint", { type = "bezier", points = { { 0.23, 1 }, { 0.32, 1 } } })
hl.curve("easeInOutCubic", { type = "bezier", points = { { 0.65, 0.05 }, { 0.36, 1 } } })
hl.curve("linear", { type = "bezier", points = { { 0, 0 }, { 1, 1 } } })
hl.curve("almostLinear", { type = "bezier", points = { { 0.5, 0.5 }, { 0.75, 1.0 } } })
hl.curve("quick", { type = "bezier", points = { { 0.15, 0 }, { 0.1, 1 } } })
hl.animation({ leaf = "global", enabled = true, speed = 10, bezier = "default" })
hl.animation({ leaf = "border", enabled = true, speed = 5.39, bezier = "easeOutQuint" })
hl.animation({ leaf = "windows", enabled = true, speed = 4.79, bezier = "easeOutQuint" })
hl.animation({ leaf = "windowsIn", enabled = true, speed = 4.1, bezier = "easeOutQuint", style = "popin 87%" })
hl.animation({ leaf = "windowsOut", enabled = true, speed = 1.49, bezier = "linear", style = "popin 87%" })
hl.animation({ leaf = "fadeIn", enabled = true, speed = 1.73, bezier = "almostLinear" })
hl.animation({ leaf = "fadeOut", enabled = true, speed = 1.46, bezier = "almostLinear" })
hl.animation({ leaf = "fade", enabled = true, speed = 3.03, bezier = "quick" })
hl.animation({ leaf = "layers", enabled = true, speed = 3.81, bezier = "easeOutQuint" })
hl.animation({ leaf = "layersIn", enabled = true, speed = 4, bezier = "easeOutQuint", style = "fade" })
hl.animation({ leaf = "layersOut", enabled = true, speed = 1.5, bezier = "linear", style = "fade" })
hl.animation({ leaf = "fadeLayersIn", enabled = true, speed = 1.79, bezier = "almostLinear" })
hl.animation({ leaf = "fadeLayersOut", enabled = true, speed = 1.39, bezier = "almostLinear" })
hl.animation({ leaf = "workspaces", enabled = true, speed = 1.94, bezier = "almostLinear", style = "fade" })
hl.animation({ leaf = "workspacesIn", enabled = true, speed = 1.21, bezier = "almostLinear", style = "fade" })
hl.animation({ leaf = "workspacesOut", enabled = true, speed = 1.94, bezier = "almostLinear", style = "fade" })

-- Scratchpads and window rules
-- Opening an empty scratchpad starts its app. Windows launched silently at login
-- do not trigger this, so nothing starts twice.
local scratchpads = {
    terminal = "ghostty",
    t3code = "t3code-desktop",
}
if not os.getenv("ARAGORN_RECOVERY") then
    scratchpads.music = "feishin"
    scratchpads["music-edit"] = "ghostty -e yazi ~/Music/navidrome/ & sleep 0.1; picard"
    scratchpads.email = "/home/maxlang/Projects/tandem-mail/scripts/launch.sh --scratchpad"
    scratchpads.todo = [=[ghostty --background-opacity=1 --class=taskwarrior --title="Tasks" -e env -u NO_COLOR taskwarrior-tui]=]
    scratchpads.im = "/home/maxlang/Projects/chord/scripts/launch.sh"
    scratchpads.calendar = [=[ghostty --background-opacity=1 --class=cmu-calendar --title="CMU Calendar" -e calendar-tui]=]
end
for name, command in pairs(scratchpads) do
    hl.workspace_rule({ workspace = "special:" .. name, gaps_in = 0, gaps_out = 10, on_created_empty = command })
end
-- The rebuild terminal matches the SUPER+K scratchpad. Waybar opens it.
hl.workspace_rule({ workspace = "special:nixos-rebuild", gaps_in = 0, gaps_out = 10 })
hl.workspace_rule({ workspace = "1", default = true })
hl.window_rule({ match = { workspace = [=[special:music]=] }, opacity = "1 1" })
hl.window_rule({ match = { title = [=[^clipse$]=] }, opacity = "0.9 0.9" })
hl.workspace_rule({ workspace = "1", default = true })
hl.window_rule({ match = { workspace = [=[special:music-edit]=] }, opacity = "0.95 0.95" })
hl.workspace_rule({ workspace = "1", default = true })
hl.window_rule({ match = { workspace = [=[special:email]=] }, opacity = "1 1" })
hl.workspace_rule({ workspace = "1", default = true })
hl.window_rule({ match = { workspace = [=[special:terminal]=] }, opacity = "0.9 0.9" })
hl.workspace_rule({ workspace = "1", default = true })
hl.window_rule({ match = { workspace = [=[special:ai]=] }, opacity = "0.8 0.8" })
hl.workspace_rule({ workspace = "1", default = true })
hl.window_rule({ match = { workspace = [=[special:todo]=] }, opacity = "1 1" })
hl.workspace_rule({ workspace = "1", default = true })
hl.window_rule({ match = { workspace = [=[special:im]=] }, opacity = "0.85 0.85" })
hl.workspace_rule({ workspace = "1", default = true })
hl.window_rule({ match = { workspace = [=[special:calendar]=] }, opacity = "1 1" })
hl.workspace_rule({ workspace = "1", default = true })
hl.window_rule({ match = { workspace = [=[special:t3code]=] }, opacity = "0.9 0.9" })
hl.window_rule({ match = { class = [=[^com\.t3tools\.T3Code$]=] }, workspace = [=[special:t3code silent]=] })
hl.workspace_rule({ workspace = "1", default = true })
hl.window_rule({ match = { title = [=[^termfilechooser$]=] }, float = true })
hl.window_rule({ match = { title = [=[^termfilechooser$]=] }, opacity = "0.8 0.8" })
hl.window_rule({ match = { title = [=[^termfilechooser$]=] }, size = [=[90% 90%]=] })
hl.window_rule({ match = { title = [=[^termfilechooser$]=] }, center = true })
hl.window_rule({ match = { title = [=[^termfilechooser$]=] }, stay_focused = true })
hl.window_rule({ match = { class = [=[.*]=] }, suppress_event = [=[maximize]=] })
hl.window_rule({ match = { class = [=[^.*\.py$]=] }, float = true })
hl.window_rule({ match = { class = [=[^.*\.py$]=] }, size = [=[400 400]=] })
hl.window_rule({ match = { class = [=[^.*\.py$]=] }, center = true })
hl.window_rule({ match = { class = [=[^$]=], title = [=[^$]=], xwayland = true, float = true, fullscreen = false, pin = false }, no_initial_focus = true })

-- Start session services and applications once per login.
hl.on("hyprland.start", function()
    hl.exec_cmd([=[/etc/nixos/artifacts/scripts/hypridle-toggle.sh session-start]=])
    hl.exec_cmd([=[nm-applet --indicator]=])
    hl.exec_cmd("hyprpaper")
    hl.exec_cmd("wlsunset -t 1500 -T 6500 -s 21:00 -S 5:30")
    hl.exec_cmd([=[batsignal -D 'hyprctl eval "hl.monitor({output=\"eDP-1\",mode=\"1440x960@60\",position=\"0x0\",scale=1})"']=])
    hl.exec_cmd([=[brave]=], { workspace = "1" })
    hl.exec_cmd([=[ghostty]=], { workspace = "special:terminal silent", no_initial_focus = true })
    hl.exec_cmd([=[t3code-desktop]=], { workspace = "special:t3code silent", no_initial_focus = true })
    hl.exec_cmd([=[/etc/nixos/artifacts/scripts/timeset.sh]=])
    hl.exec_cmd([=[hyprctl setcursor Bibata-Original-Ice 24]=])
    if os.getenv("ARAGORN_RECOVERY") then
        hl.exec_cmd("waybar")
    else
        hl.exec_cmd("uair & uairctl jump 5")
        hl.exec_cmd("python3 ~/.config/waybar/fullscreen.py")
        hl.exec_cmd("notification-control session-start")
        hl.exec_cmd("sway-audio-idle-inhibit")
        hl.exec_cmd([=[feishin]=], { workspace = "special:music silent", no_initial_focus = true })
        hl.exec_cmd([=[/home/maxlang/Projects/chord/scripts/launch.sh]=], { workspace = "special:im silent", no_initial_focus = true })
        hl.exec_cmd([=[ghostty --background-opacity=1 --class=cmu-calendar --title="CMU Calendar" -e calendar-tui]=], { workspace = "special:calendar silent", no_initial_focus = true })
        hl.exec_cmd([=[clipse -listen]=])
        hl.exec_cmd([=[python3 -m http.server 8778 --bind 127.0.0.1 --directory /home/maxlang/Documents/tools/phone-webcam]=])
    end
end)

hl.bind("SUPER + CTRL + ALT + L", hl.dsp.exec_cmd([=[pidof hyprlock || /etc/nixos/artifacts/scripts/keyboard-remap-toggle.sh lock]=]), { locked = true })
hl.bind("SUPER + Z", hl.dsp.exec_cmd([=[zeditor]=]))
hl.bind("SUPER + ALT + Z", hl.dsp.exec_cmd([=[zeditor -n /tmp/quick]=]))
hl.bind("SUPER + G", hl.dsp.exec_cmd([=[ghostty]=]))
hl.bind("SUPER + T", hl.dsp.workspace.toggle_special("todo"))
hl.bind("SUPER + ALT + T", hl.dsp.exec_cmd([=[ghostty]=]))
hl.bind("SUPER + Q", hl.dsp.window.close())
hl.bind("SUPER + SHIFT + ALT + K", hl.dsp.exec_cmd([=[hyprctl kill]=]))
hl.bind("CTRL + SUPER + ALT + K", hl.dsp.exec_cmd([=[/etc/nixos/artifacts/scripts/ghostty-codex-tab.sh]=]))
hl.bind("SUPER + Y", hl.dsp.exec_cmd([=[ghostty -e yazi]=]))
hl.bind("SUPER + B", hl.dsp.exec_cmd([=[brave]=]))
hl.bind("SUPER + ALT + E", hl.dsp.exec_cmd([=[rofimoji]=]))
hl.bind("SUPER + ALT + N", hl.dsp.exec_cmd([=[/home/maxlang/.local/share/topspin-wine-runtime/topspin-wine]=]))
hl.bind("SUPER + CTRL + ALT + M", hl.dsp.exec_cmd([=[bash /etc/nixos/artifacts/scripts/rofi-beats.sh]=]))
hl.bind("CTRL + SHIFT + ALT + F", hl.dsp.window.fullscreen({ mode = "fullscreen" }))
hl.bind("CTRL + SHIFT + ALT + code:57", hl.dsp.exec_cmd([=[/etc/nixos/artifacts/scripts/nixos-rebuild-waybar.sh start]=]))
hl.bind("SUPER + SPACE", hl.dsp.exec_cmd([=[rofi -show drun]=]))
hl.bind("SUPER + P", hl.dsp.exec_cmd([=[zeditor /etc/nixos /etc/nixos/modules/nixos/maxlang.nix:78 -n]=]))
hl.bind("ALT + left", hl.dsp.focus({ direction = "left" }))
hl.bind("ALT + right", hl.dsp.focus({ direction = "right" }))
hl.bind("ALT + up", hl.dsp.focus({ direction = "up" }))
hl.bind("ALT + down", hl.dsp.focus({ direction = "down" }))
for workspace = 1, 10 do
    local key = tostring(workspace % 10)
    local target = tostring(workspace)
    hl.bind("SUPER + " .. key, hl.dsp.focus({ workspace = target }))
    hl.bind("SUPER + SHIFT + " .. key, hl.dsp.window.move({ workspace = target, follow = false }))
    hl.bind("SUPER + SHIFT + CTRL + " .. key, hl.dsp.window.move({ workspace = target, follow = true }))
end

hl.bind("SUPER + M", hl.dsp.workspace.toggle_special("music"))
hl.bind("SUPER + SHIFT + M", hl.dsp.window.move({ workspace = "special:music", follow = true }))
hl.bind("SUPER + ALT + M", hl.dsp.workspace.toggle_special("music-edit"))
hl.bind("SUPER + ALT + SHIFT + M", hl.dsp.window.move({ workspace = "special:music-edit", follow = true }))
hl.bind("SUPER + V", hl.dsp.exec_cmd([=[hyprctl clients -j | jq -e 'any(.[]; .title == "clipse")' >/dev/null && hyprctl eval 'hl.dispatch(hl.dsp.window.close({window="title:^clipse$"}))' || bash /etc/nixos/packages/popup-launch/popup-launch.sh clipse 1100 700 clipse]=]))
hl.bind("SUPER + E", hl.dsp.workspace.toggle_special("email"))
hl.bind("SUPER + SHIFT + E", hl.dsp.window.move({ workspace = "special:email", follow = true }))
hl.bind("SUPER + K", hl.dsp.workspace.toggle_special("terminal"))
hl.bind("SUPER + D", hl.dsp.workspace.toggle_special("im"))
hl.bind("SUPER + SHIFT + D", hl.dsp.window.move({ workspace = "special:im", follow = true }))
hl.bind("SUPER + C", hl.dsp.workspace.toggle_special("calendar"))
hl.bind("SUPER + SHIFT + C", hl.dsp.window.move({ workspace = "special:calendar", follow = true }))
hl.bind("SUPER + L", hl.dsp.workspace.toggle_special("t3code"))
hl.bind("SUPER + SHIFT + L", hl.dsp.window.move({ workspace = "special:t3code", follow = true }))
hl.bind("SUPER + right", hl.dsp.focus({ workspace = "e+1" }))
hl.bind("SUPER + left", hl.dsp.focus({ workspace = "e-1" }))
hl.bind("SUPER + mouse:272", hl.dsp.window.drag(), { mouse = true })
hl.bind("SUPER + mouse:273", hl.dsp.window.resize(), { mouse = true })
hl.bind("CTRL + F10", hl.dsp.exec_cmd([=[/etc/nixos/artifacts/scripts/toggle-airplane-mode.sh]=]), { locked = true })
hl.bind("XF86AudioRaiseVolume", hl.dsp.exec_cmd([=[wpctl set-volume @DEFAULT_AUDIO_SINK@ 5%+]=]), { repeating = true, locked = true })
hl.bind("XF86AudioLowerVolume", hl.dsp.exec_cmd([=[wpctl set-volume @DEFAULT_AUDIO_SINK@ 5%-]=]), { repeating = true, locked = true })
hl.bind("XF86AudioMute", hl.dsp.exec_cmd([=[wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle]=]), { repeating = true, locked = true })
hl.bind("XF86AudioMicMute", hl.dsp.exec_cmd([=[wpctl set-mute @DEFAULT_AUDIO_SOURCE@ toggle]=]), { repeating = true, locked = true })
hl.bind("XF86MonBrightnessUp", hl.dsp.exec_cmd([=[brightnessctl s 5%+]=]), { repeating = true, locked = true })
hl.bind("XF86MonBrightnessDown", hl.dsp.exec_cmd([=[brightnessctl s 5%-]=]), { repeating = true, locked = true })
hl.bind("CTRL + XF86MonBrightnessUp", hl.dsp.exec_cmd([=[brightnessctl -d chromeos::kbd_backlight set 5%+]=]), { repeating = true, locked = true })
hl.bind("CTRL + XF86MonBrightnessDown", hl.dsp.exec_cmd([=[brightnessctl -d chromeos::kbd_backlight set 5%-]=]), { repeating = true, locked = true })
hl.bind("CTRL + SHIFT + XF86MonBrightnessDown", hl.dsp.exec_cmd([=[brightnessctl set 1%]=]), { repeating = true, locked = true })
hl.bind("XF86AudioNext", hl.dsp.exec_cmd([=[playerctl --player=firefox,%any next]=]), { locked = true })
hl.bind("XF86AudioPause", hl.dsp.exec_cmd([=[playerctl --player=firefox,%any play-pause]=]), { locked = true })
hl.bind("XF86AudioPlay", hl.dsp.exec_cmd([=[playerctl --player=firefox,%any play-pause]=]), { locked = true })
hl.bind("XF86AudioPrev", hl.dsp.exec_cmd([=[playerctl --player=firefox,%any previous]=]), { locked = true })
hl.bind("Print", hl.dsp.exec_cmd([=[grimblast copy area]=]))
hl.bind("ALT + Print", hl.dsp.exec_cmd([=[grimblast save area]=]))
hl.bind("CTRL + Print", hl.dsp.exec_cmd([=[grimblast --notify copy output]=]))
hl.bind("CTRL + ALT + Print", hl.dsp.exec_cmd([=[grimblast --notify save output]=]))
hl.bind("switch:on:Lid Switch", hl.dsp.exec_cmd([=[/etc/nixos/artifacts/scripts/hypridle-toggle.sh lid-close]=]), { locked = true })
hl.bind("switch:off:Lid Switch", hl.dsp.exec_cmd([=[/etc/nixos/artifacts/scripts/hypridle-toggle.sh lid-open]=]), { locked = true })
