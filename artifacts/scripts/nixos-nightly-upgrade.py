"""Update flake inputs, test the result, and activate it only if it works.

The candidate is the configuration that is running now, with newer inputs.
Unfinished edits in the checkout are never deployed. In order:

  1. Update a private copy of the lock file and build the system.
  2. Boot the candidate desktop in a VM and use it (the flake's checks).
  3. Activate it without touching the boot menu, then check the live system.
  4. Only now make it the boot default and save the lock file to the checkout.

Any failure before step 4 leaves, or puts back, the old configuration. A crash
or power loss does too, because the old one is still the boot default.

Problems that pass by themselves (offline, on battery) are retried by the next
hourly timer. Real failures end the day's attempt and notify the desktop.
"""

import json
import os
from pathlib import Path
import pwd
import re
import shutil
import subprocess
import sys
import time
import traceback

CONFIG = json.loads(Path(os.environ["NIGHTLY_UPGRADE_CONFIG"]).read_text())
STATE = Path("/var/lib/nixos-upgrade")
SOURCE = STATE / "source"
CURRENT = Path("/run/current-system")
PROFILE = Path("/nix/var/nix/profiles/system")
CHECKOUT_LOCK = Path(CONFIG["checkout"]) / "flake.lock"
DAY = 24 * 60 * 60
NETWORK_ERROR = re.compile(
    r"unable to download|[Cc]ould not resolve|using cached version|"
    r"[Cc]onnection (refused|reset|timed out)|HTTP error (403|429|5\d\d)"
)


class Retry(Exception):
    """Nothing is wrong with the update; try again next hour."""


class Rejected(Exception):
    """The update is bad. The old configuration stays."""


def log(message):
    print(message, flush=True)


def run(*command, **options):
    """Run a command with its output going to the journal."""
    return subprocess.run([str(part) for part in command], **options)


def output(*command):
    result = run(*command, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
    return result.stdout.strip()


def load_state():
    try:
        return json.loads((STATE / "state.json").read_text())
    except FileNotFoundError:
        return {}


def save_json(path, data):
    temporary = path.with_suffix(".tmp")
    temporary.write_text(json.dumps(data, indent=2) + "\n")
    temporary.chmod(0o644)
    temporary.replace(path)


def save_state(**changes):
    save_json(STATE / "state.json", load_state() | changes)


def notify(title, body):
    """Leave a notice for the desktop. It survives until the next login."""
    log(f"{title}: {body}")
    save_json(STATE / "notice.json", {"id": time.time_ns(), "title": title, "body": body})
    if user_bus().exists():
        run(*as_user(), "systemctl", "--user", "start", "--no-block", "nixos-upgrade-notify.service")


def user_bus():
    return Path(f"/run/user/{pwd.getpwnam(CONFIG['user']).pw_uid}/bus")


def as_user():
    runtime = user_bus().parent
    return ["runuser", "-u", CONFIG["user"], "--", "env", f"XDG_RUNTIME_DIR={runtime}",
            f"DBUS_SESSION_BUS_ADDRESS=unix:path={runtime}/bus"]


# --- Preconditions ---------------------------------------------------------

def due(state):
    """One finished attempt per day, counting days from the start hour."""
    def day(timestamp):
        return time.localtime(timestamp - CONFIG["startHour"] * 3600)[:3]

    # A clock that is behind (just booted, not synchronized) is never due.
    return day(time.time()) > day(state.get("lastAttempt", 0))


def online():
    return all(
        run("curl", "--fail", "--silent", "--location", "--max-time", "10", "--output", "/dev/null", url
            ).returncode == 0
        for url in CONFIG["probeUrls"]
    )


def wait_until_online():
    # The timer often fires at the moment of waking, before Wi-Fi is back.
    deadline = time.monotonic() + CONFIG["networkWait"]
    while not online():
        if time.monotonic() > deadline:
            raise Retry("no usable internet connection")
        time.sleep(5)


# --- Building and testing --------------------------------------------------

def capture(*command):
    """Show output live while keeping it for error classification."""
    lines = []
    with subprocess.Popen([str(part) for part in command], stdout=subprocess.PIPE,
                          stderr=subprocess.STDOUT, text=True) as process:
        for line in process.stdout:
            print(line, end="", flush=True)
            lines.append(line)
    return process.returncode, "".join(lines)


def update_inputs(base):
    origin = base / "config-source"
    if not (origin / "flake.lock").is_file():
        raise Rejected("the running system does not record its source; rebuild once by hand")
    shutil.rmtree(SOURCE, ignore_errors=True)
    shutil.copytree(origin.resolve(), SOURCE, symlinks=True)
    for path in (SOURCE, SOURCE / "flake.lock"):
        path.chmod(path.stat().st_mode | 0o200)
    code, text = capture("nix", "flake", "update", "--refresh", "--flake", f"path:{SOURCE}")
    # Nix may exit successfully after falling back to stale cached inputs.
    if NETWORK_ERROR.search(text):
        raise Retry("could not download the newest inputs")
    if code != 0:
        raise Rejected("updating the flake inputs failed")


def build(attribute, link):
    # Evaluate separately: the evaluator holds gigabytes until it exits, which
    # the VM and the desktop need while the build runs.
    evaluation = run("nix", "path-info", "--impure", "--derivation", f"path:{SOURCE}#{attribute}",
                     stdout=subprocess.PIPE, text=True)
    if evaluation.returncode != 0:
        return False
    return run("nix", "build", "--print-build-logs", "--keep-going", "--out-link", link,
               f"{evaluation.stdout.strip()}^*").returncode == 0


def require_memory():
    """Never compete with the desktop for memory; it would lose its apps."""
    meminfo = dict(line.split(":") for line in Path("/proc/meminfo").read_text().splitlines())
    if int(meminfo["MemAvailable"].split()[0]) < CONFIG["minFreeMemory"] * 1024:
        raise Retry("not enough free memory")


def build_candidate():
    link = STATE / "candidate"  # Also protects the build from garbage collection.
    if not build(f"nixosConfigurations.{CONFIG['host']}.config.system.build.toplevel", link):
        if not online():
            raise Retry("lost the internet connection while building")
        raise Rejected("the updated system does not build")
    return link.resolve()


def run_vm_tests():
    for name in CONFIG["checks"]:
        # Closing the lid during a test can time it out, so confirm a failure.
        for attempt in (1, 2):
            require_memory()
            log(f"Running the {name} VM test (attempt {attempt})")
            if build(f"checks.x86_64-linux.{name}", STATE / f"check-{name}"):
                break
            if not online():
                raise Retry(f"lost the internet connection during the {name} test")
            require_memory()
        else:
            raise Rejected(f"the {name} VM test failed")


# --- Live health -----------------------------------------------------------

def unit_states(prefix=()):
    """Map every loaded service to (active state, sub state)."""
    text = output(*prefix, "systemctl", *(["--user"] if prefix else []), "list-units", "--all",
                  "--type=service", "--plain", "--no-legend", "--no-pager")
    rows = [line.split(None, 4) for line in text.splitlines()]
    return {row[0]: (row[2], row[3]) for row in rows if len(row) >= 4}


def snapshot():
    broken = {("failed", "failed"), ("activating", "auto-restart")}
    system = unit_states()
    session = unit_states(as_user()) if user_bus().exists() else {}
    return {
        "broken": {name for name, state in system.items() if state in broken},
        "critical": {name for name in CONFIG["criticalUnits"] if system.get(name, "")[0:1] == ("active",)}
        | {f"{name} (session)" for name in CONFIG["criticalUserUnits"]
           if session.get(name, "")[0:1] == ("active",)},
        "online": online(),
    }


def problems(before):
    now = snapshot()
    stopped = before["critical"] - now["critical"]
    if not user_bus().exists():  # The user logged out; that is not a failure.
        stopped = {name for name in stopped if not name.endswith(" (session)")}
    found = [f"{name} stopped" for name in sorted(stopped)]
    found += [f"{name} fails" for name in sorted(now["broken"] - before["broken"])]
    if before["online"] and not now["online"]:
        found.append("the internet connection broke")
    return found


def settled_problems(before):
    """Allow services time to start, then require two clean checks in a row."""
    deadline = time.monotonic() + CONFIG["healthWait"]
    clean = 0
    while True:
        found = problems(before)
        clean = 0 if found else clean + 1
        if clean == 2:
            return []
        if found and time.monotonic() > deadline:
            return found
        time.sleep(CONFIG["healthInterval"])


# --- Activation ------------------------------------------------------------

def switch(system, action):
    return run(system / "bin/switch-to-configuration", action).returncode


def needs_reboot(base, candidate):
    """NixOS refuses to live-switch when these components change."""
    def inhibitors(system):
        path = system / "switch-inhibitors"
        return json.loads(path.read_text()) if path.exists() else {}

    old, new = inhibitors(base), inhibitors(candidate)
    return any(old[key] != new[key] for key in old.keys() & new.keys())


def activate(base, candidate):
    before = snapshot()
    code = switch(candidate, "test")
    if CURRENT.resolve() != candidate:
        raise Rejected("the updated system refused to activate")
    # Exit status alone is not a verdict: a VPN that needed one retry sets it.
    if code != 0:
        log(f"Activation reported status {code}; checking the system")
    found = settled_problems(before)
    if found:
        roll_back(base, before, ", ".join(found))


def roll_back(base, before, reason):
    log(f"Rolling back: {reason}")
    switch(base, "test")
    remaining = settled_problems(before)
    if CURRENT.resolve() != base or remaining:
        raise Rejected(f"{reason}. Rollback left problems ({', '.join(remaining) or 'not active'}); "
                       "reboot to return to the old system")
    raise Rejected(f"{reason}, so it was rolled back")


def make_boot_default(base, candidate, live):
    old_default = PROFILE.resolve()
    if (run("nix-env", "--profile", PROFILE, "--set", candidate).returncode == 0
            and switch(candidate, "boot") == 0):
        return
    run("nix-env", "--profile", PROFILE, "--set", old_default)
    switch(old_default, "boot")
    if live:
        switch(base, "test")
    raise Rejected("the boot menu could not be updated")


def save_lock(base):
    """Hand the tested lock to the checkout, unless it was edited meanwhile."""
    # After an update that waits for a reboot, the checkout is already newer
    # than the running system, but it still holds what this script saved.
    current = CHECKOUT_LOCK.read_text()
    if current not in ((base / "config-source/flake.lock").read_text(), load_state().get("savedLock")):
        log(f"{CHECKOUT_LOCK} has other changes; leaving it alone")
        return
    owner = CHECKOUT_LOCK.stat()
    temporary = CHECKOUT_LOCK.with_name(".flake.lock.nightly")
    shutil.copyfile(SOURCE / "flake.lock", temporary)
    os.chown(temporary, owner.st_uid, owner.st_gid)
    temporary.chmod(owner.st_mode & 0o777)
    temporary.replace(CHECKOUT_LOCK)
    save_state(savedLock=CHECKOUT_LOCK.read_text())


# --- Boot fallback ---------------------------------------------------------

def boot_parts(system):
    return [str((Path(system) / part).resolve()) for part in ("kernel", "systemd")]


def failed_boots():
    """Systems whose boot menu entry has used up its tries."""
    entries = Path("/boot/loader/entries")
    found = [re.search(r"init=(\S+)/init\b", entry.read_text())
             for entry in entries.glob("nixos-*+0*.conf")]
    return {match.group(1) for match in found if match}


def after_boot():
    """Report when the boot loader gave up on the newest configuration."""
    default = PROFILE.resolve()
    if Path("/run/booted-system").resolve() == default or str(default) not in failed_boots():
        return
    state = load_state()
    if state.get("reportedFallback") == str(default):
        return
    save_state(reportedFallback=str(default))
    # The VM cannot catch a kernel that dislikes this laptop. Do not offer the
    # same one again. If the kernel did not change, it is not to blame.
    if boot_parts(default) != boot_parts("/run/booted-system"):
        save_state(unbootable=[*state.get("unbootable", []), boot_parts(default)])
    notify("NixOS started an older configuration",
           "The newest one failed to boot, so the boot loader fell back. "
           "Details: journalctl --list-boots")


# --- Main ------------------------------------------------------------------

def upgrade():
    # Resolve once: a manual rebuild may move the link while this runs.
    base = CURRENT.resolve()
    wait_until_online()
    # T3 preferences are kept in the repository; this never affects the update.
    if CONFIG["prepare"]:
        run(*as_user(), *CONFIG["prepare"])
    require_memory()
    update_inputs(base)
    if (SOURCE / "flake.lock").read_bytes() == (base / "config-source/flake.lock").read_bytes():
        return "already up to date"
    candidate = build_candidate()
    if boot_parts(candidate) in load_state().get("unbootable", []):
        raise Rejected("it still has the kernel that failed to boot")
    run_vm_tests()
    if CURRENT.resolve() != base:
        raise Retry("the system was rebuilt by hand during the update")
    live = not needs_reboot(base, candidate)
    try:
        if live:
            activate(base, candidate)
        make_boot_default(base, candidate, live)
    except Rejected:
        raise
    except Exception:
        # A bug here must not leave an unchecked system running.
        if CURRENT.resolve() == candidate != PROFILE.resolve():
            switch(base, "test")
        raise
    save_lock(base)
    return "activated" if live else "installed for the next reboot"


def warn_when_stale(state):
    now = time.time()
    age = now - state.get("lastSuccess", now)
    if age > CONFIG["staleDays"] * DAY and now - state.get("lastStaleNotice", 0) > DAY:
        save_state(lastStaleNotice=now)
        notify("NixOS updates are not running",
               f"The last successful update was {int(age / DAY)} days ago. It needs power and internet.")


def main():
    STATE.mkdir(parents=True, exist_ok=True)
    if sys.argv[1:] == ["--after-boot"]:
        return after_boot()
    if "lastSuccess" not in load_state():
        save_state(lastSuccess=time.time())  # Start the staleness clock.
    force = STATE / "force"
    state = load_state()
    if not force.exists() and not due(state):
        return None
    try:
        if run("systemd-ac-power").returncode != 0:
            raise Retry("running on battery")
        result = upgrade()
    except Retry as reason:
        log(f"Not updated, will retry within the hour: {reason}")
        warn_when_stale(state)
        return None
    except Exception as reason:
        if not isinstance(reason, Rejected):
            traceback.print_exc()
        finish(force)
        notify("NixOS update rejected", f"Still on the old configuration: {reason}. "
                                        "Details: journalctl -u nixos-upgrade")
        return 1
    finish(force)
    save_state(lastSuccess=time.time())
    log(f"Update {result}")
    return None


def finish(force):
    force.unlink(missing_ok=True)
    save_state(lastAttempt=time.time())


if __name__ == "__main__":
    sys.exit(main())
