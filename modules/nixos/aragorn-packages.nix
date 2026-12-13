{ pkgs, user, userApps, ... }: {
  users.users.${user}.packages = with pkgs; [
    wtype taskwarrior3 taskwarrior-tui xdg-desktop-portal-termfilechooser
    shotcut
  ] ++ (with userApps; [
    calendarTui topspin blueferry waybar-bluetooth
    control yazi-picker-wrapper t3-settings-sync
  ]);
}
