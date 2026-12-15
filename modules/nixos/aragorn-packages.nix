{ pkgs, user, userApps, lib, fallback ? false, ... }: {
  users.users.${user}.packages = with pkgs; [
    wtype xdg-desktop-portal-termfilechooser
  ] ++ lib.optionals (!fallback) (with pkgs; [
    taskwarrior3 taskwarrior-tui shotcut
  ]) ++ (with userApps; [
    calendarTui topspin blueferry waybar-bluetooth
    control yazi-picker-wrapper t3-settings-sync
  ]);
}
