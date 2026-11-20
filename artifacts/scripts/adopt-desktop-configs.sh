#!/usr/bin/env bash
# Preserve the three pre-existing desktop configs before Home Manager links them.
set -euo pipefail

config_home=${1:?configuration directory required}
state_home=${2:?state directory required}
backup_dir=

for relative in waybar/config.jsonc waybar/style.css kwalletrc; do
    target="$config_home/$relative"
    # Home Manager owns its symlinks. Leave other file types for its checks.
    [[ -f "$target" && ! -L "$target" ]] || continue

    if [[ -z "$backup_dir" ]]; then
        backup_root="$state_home/home-manager/desktop-config-backups"
        install -d -m 0700 "$backup_root"
        backup_dir=$(mktemp -d "$backup_root/backup.XXXXXXXX")
    fi
    destination="$backup_dir/$relative"
    install -d -m 0700 "$(dirname "$destination")"
    mv --no-clobber -- "$target" "$destination"
    printf 'Preserved %s at %s\n' "$target" "$destination"
done
