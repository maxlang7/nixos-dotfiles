#!/usr/bin/env bash
set -eu

# If either radio is enabled, turn both off; otherwise turn both on.
if rfkill --noheadings --raw --output SOFT list wifi bluetooth | grep -qx unblocked; then
    rfkill block wifi
    rfkill block bluetooth
else
    rfkill unblock wifi
    rfkill unblock bluetooth
fi
