# Encrypted daily copy of T3 Code's history to up. Run by t3-history-backup.timer.
# Shares the restic repository and password made by ~/.config/aragorn-backup.
# Usage: t3-history-backup [--force]   (--force ignores the once-a-day limit)
# Never deletes old snapshots.
set -euo pipefail
umask 077

userdata="$HOME/.t3/userdata"
state="$HOME/.local/state/t3-history-backup"
snapshot="$state/statev2.sqlite"
stamp="$state/last-success"
export RESTIC_REPOSITORY="sftp:up:/home/maxlang/backups/aragorn"
export RESTIC_PASSWORD_FILE="$HOME/.config/aragorn-backup/password"

mkdir -p "$state"
exec 9>"$state/lock"
flock -n 9 || { echo "Another run is in progress."; exit 0; }

now=$(date +%s)
[ -e "$state/first-run" ] || touch "$state/first-run"
last=$(stat -c %Y "$stamp" 2>/dev/null || stat -c %Y "$state/first-run")

# Warn at most once a day when backups have quietly stopped working.
warn_if_stale() {
  [ $((now - last)) -gt $((7 * 86400)) ] || return 0
  [ -z "$(find "$state/warned" -mmin -1440 2>/dev/null)" ] || return 0
  notify-send -u critical "T3 history backup is $(((now - last) / 86400)) days old" \
    "See: journalctl --user -u t3-history-backup" && touch "$state/warned" || true
}
cleanup() {
  status=$?
  rm -f "$snapshot" "$snapshot-journal" "$snapshot-wal" "$snapshot-shm"
  [ "$status" = 0 ] || warn_if_stale
}
trap cleanup EXIT

if [ "${1:-}" != --force ] && [ -e "$stamp" ] && [ $((now - last)) -lt $((20 * 3600)) ]; then
  exit 0
fi

if ! ssh -o BatchMode=yes -o ConnectTimeout=8 up true; then
  echo "up is unreachable; trying again next hour."
  warn_if_stale
  exit 0
fi

# T3 writes to this database constantly, so take a consistent copy first.
rm -f "$snapshot"
sqlite3 -readonly "$userdata/statev2.sqlite" ".timeout 30000" ".backup '$snapshot'"
[ "$(sqlite3 "$snapshot" 'pragma quick_check(1)')" = ok ] || { echo "The database copy is damaged." >&2; exit 1; }

systemd-inhibit --what=sleep --who=t3-history-backup --why="Backing up T3 history to up" \
  nice -n 10 restic backup --quiet --tag t3-history "$snapshot" "$userdata/attachments"

touch "$stamp"
echo "T3 history backed up to up."
