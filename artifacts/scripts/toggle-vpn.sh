#!/usr/bin/env bash
set -euo pipefail

[[ -r /etc/nixos/private/vpn-interface ]] || exit 0
interface=$(cat /etc/nixos/private/vpn-interface)
unit="wireguard-$interface.service"
if systemctl is-active --quiet "$unit"; then
    exec systemctl stop "$unit"
fi
exec systemctl start "$unit"
