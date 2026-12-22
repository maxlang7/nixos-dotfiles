#!/usr/bin/env bash
set -euo pipefail

[[ -r /etc/nixos/private/run-streak-start ]] || exit 0
read -r start < /etc/nixos/private/run-streak-start
[[ $start =~ ^[0-9]+$ ]] || exit 1
echo "$(( ($(date +%s) - start) / 86400 ))"
