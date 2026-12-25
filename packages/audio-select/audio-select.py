#!/usr/bin/env python3

import argparse
import curses
import os
import queue
import re
import subprocess
import sys
import tempfile
import textwrap
import threading
from dataclasses import dataclass
from pathlib import Path


TEST_TRACK = Path(
    os.environ.get(
        "AUDIO_SELECT_TEST_TRACK",
        "/home/maxlang/Music/test/04 Portugal. The Man - Feel It Still.m4a",
    )
)
TEST_TRACK_START = 35
TEST_SECONDS = 5
TEST_FRAMES = 48_000 * TEST_SECONDS

# These match the "signal" values in artifacts/waybar/config.jsonc.
NETWORK_SIGNAL = 15
BLUETOOTH_SIGNAL = 16


@dataclass(frozen=True)
class Node:
    id: int
    name: str
    default: bool = False


@dataclass(frozen=True)
class WifiNetwork:
    ssid: str
    signal: int
    security: str
    active: bool
    profile_uuid: str | None = None

    @property
    def id(self):
        return self.ssid

    @property
    def name(self):
        security = self.security or "Open"
        return f"{self.ssid}  {self.signal}%  {security}"

    @property
    def default(self):
        return self.active


@dataclass(frozen=True)
class VpnProfile:
    uuid: str
    profile_name: str
    kind: str
    active: bool
    nm_unmanaged: bool = False

    @property
    def id(self):
        return self.uuid

    @property
    def name(self):
        label = "WireGuard" if self.kind == "wireguard" else "VPN"
        return f"{self.profile_name}  {label}"

    @property
    def default(self):
        return self.active


@dataclass(frozen=True)
class BluetoothDevice:
    address: str
    alias: str
    paired: bool
    trusted: bool
    connected: bool
    blocked: bool
    battery: int | None = None

    @property
    def id(self):
        return self.address

    @property
    def name(self):
        flags = []
        if self.connected:
            flags.append("connected")
        elif self.paired:
            flags.append("paired")
        else:
            flags.append("new")
        if self.trusted:
            flags.append("trusted")
        if self.battery is not None:
            flags.append(f"{self.battery}%")
        return f"{self.alias}  {' · '.join(flags)}"

    @property
    def default(self):
        return self.connected


@dataclass(frozen=True)
class PowerAction:
    id: str
    name: str
    command: tuple[str, ...]
    confirm: bool = True

    @property
    def default(self):
        return False


POWER_ACTIONS = (
    PowerAction("lock", "Lock screen", ("hyprlock",), False),
    PowerAction("suspend", "Suspend", ("systemctl", "suspend")),
    PowerAction("hibernate", "Hibernate", ("systemctl", "hibernate")),
    PowerAction("logout", "Log out of Hyprland", ("hyprctl", "dispatch", "hl.dsp.exit()")),
    PowerAction("reboot", "Restart computer", ("systemctl", "reboot")),
    PowerAction("poweroff", "Shut down computer", ("systemctl", "poweroff")),
)


def run(command, *, check=True, input_text=None, timeout=None):
    return subprocess.run(
        command,
        check=check,
        text=True,
        input=input_text,
        timeout=timeout,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )


def split_nmcli(line):
    fields = []
    current = []
    escaped = False
    for character in line:
        if escaped:
            current.append(character)
            escaped = False
        elif character == "\\":
            escaped = True
        elif character == ":":
            fields.append("".join(current))
            current = []
        else:
            current.append(character)
    if escaped:
        current.append("\\")
    fields.append("".join(current))
    return fields


def parse_wifi_rows(output, profiles):
    strongest = {}
    for line in output.splitlines():
        fields = split_nmcli(line)
        if len(fields) != 4:
            continue
        in_use, ssid, signal, security = fields
        if not ssid:
            continue
        try:
            strength = int(signal)
        except ValueError:
            continue
        network = WifiNetwork(
            ssid=ssid,
            signal=strength,
            security=security,
            active=in_use == "*",
            profile_uuid=profiles.get(ssid),
        )
        previous = strongest.get(ssid)
        if previous is None or network.active or strength > previous.signal:
            strongest[ssid] = network
    return sorted(strongest.values(), key=wifi_order)


def wifi_order(network):
    return (not network.active, not network.profile_uuid, -network.signal, network.ssid.lower())


def merge_networks(shown, found):
    """Update signals in place and append new networks, so no key changes meaning."""
    latest = {network.ssid: network for network in found}
    kept = [latest.pop(network.ssid, network) for network in shown]
    return kept + sorted(latest.values(), key=wifi_order)


def get_connection_rows():
    result = run(
        [
            "nmcli", "-t", "--escape", "yes",
            "-f", "NAME,UUID,TYPE,DEVICE,ACTIVE", "connection", "show",
        ]
    )
    rows = []
    for line in result.stdout.splitlines():
        fields = split_nmcli(line)
        if len(fields) == 5:
            rows.append(fields)
    return rows


def wireguard_interface_up(name):
    flags_path = Path("/sys/class/net") / name / "flags"
    try:
        flags = int(flags_path.read_text().strip(), 16)
    except (OSError, ValueError):
        return False
    return bool(flags & 1)  # IFF_UP


def networkmanager_unmanages_device(name):
    result = run(
        ["nmcli", "-g", "GENERAL.NM-MANAGED", "device", "show", name],
        check=False,
    )
    return result.returncode == 0 and result.stdout.strip().lower() == "no"


def wifi_radio_enabled():
    return run(["nmcli", "-g", "WIFI", "radio"], check=False).stdout.strip() == "enabled"


def get_saved_wifi_profiles(connection_rows):
    active = {uuid: state == "yes" for _, uuid, kind, _, state in connection_rows if kind == "802-11-wireless"}
    if not active:
        return {}
    # One nmcli call for every profile. A call per profile made the menu slow to open.
    command = ["nmcli", "-e", "no", "-g", "connection.uuid,802-11-wireless.ssid", "connection", "show"]
    for uuid in active:
        command += ["uuid", uuid]
    return parse_wifi_profiles(run(command, check=False).stdout, active)


def parse_wifi_profiles(output, active):
    profiles = {}
    lines = output.splitlines()
    for uuid, ssid in zip(lines[::3], lines[1::3]):
        if ssid and (ssid not in profiles or active.get(uuid)):
            profiles[ssid] = uuid
    return profiles


def get_networks(*, rescan=False):
    connection_rows = get_connection_rows()
    profiles = get_saved_wifi_profiles(connection_rows)
    wifi_output = ""
    if wifi_radio_enabled():
        wifi_output = run(
            [
                "nmcli", "-t", "--escape", "yes",
                "-f", "IN-USE,SSID,SIGNAL,SECURITY",
                "device", "wifi", "list", "--rescan", "yes" if rescan else "no",
            ]
        ).stdout
    wifi = parse_wifi_rows(wifi_output, profiles)
    vpns = []
    for name, uuid, kind, _, active in connection_rows:
        if kind not in ("vpn", "wireguard"):
            continue
        wireguard_up = kind == "wireguard" and wireguard_interface_up(name)
        vpns.append(
            VpnProfile(
                uuid=uuid,
                profile_name=name,
                kind=kind,
                active=active == "yes" or wireguard_up,
                nm_unmanaged=(
                    kind == "wireguard" and networkmanager_unmanages_device(name)
                ),
            )
        )
    vpns.sort(key=lambda item: (not item.active, item.profile_name.lower()))
    return wifi, vpns


def parse_bluetooth_info(address, output):
    values = {}
    for line in output.splitlines():
        key, separator, value = line.strip().partition(":")
        if separator:
            values[key] = value.strip()
    battery_tokens = values.get("Battery Percentage", "").split()
    try:
        battery_percent = int(battery_tokens[0].strip("()"), 0)
    except (IndexError, ValueError):
        battery_percent = None
    return BluetoothDevice(
        address=address,
        alias=values.get("Alias") or values.get("Name") or address,
        paired=values.get("Paired") == "yes",
        trusted=values.get("Trusted") == "yes",
        connected=values.get("Connected") == "yes",
        blocked=values.get("Blocked") == "yes",
        battery=battery_percent,
    )


def get_bluetooth_devices():
    result = run(["bluetoothctl", "devices"], check=False)
    devices = []
    for line in result.stdout.splitlines():
        match = re.match(r"Device\s+([0-9A-Fa-f:]{17})\s+", line)
        if not match:
            continue
        address = match.group(1)
        info = run(["bluetoothctl", "info", address], check=False)
        if info.returncode == 0:
            devices.append(parse_bluetooth_info(address, info.stdout))
    return sorted(devices, key=lambda item: (not item.connected, not item.paired, item.alias.lower()))


def bluetooth_powered():
    return "Powered: yes" in run(["bluetoothctl", "show"], check=False).stdout


def parse_status(status):
    outputs = []
    inputs = []
    section = None
    in_audio = False

    for line in status.splitlines():
        if line == "Audio":
            in_audio = True
            continue
        if in_audio and line == "Video":
            break
        if not in_audio:
            continue

        if "Sinks:" in line:
            section = outputs
            continue
        if "Sources:" in line:
            section = inputs
            continue
        if any(label in line for label in ("Devices:", "Filters:", "Streams:")):
            section = None
            continue
        if section is None:
            continue

        match = re.search(r"(?P<default>\*)?\s*(?P<id>\d+)\.\s+(?P<name>.*?)\s*(?:\[[^]]*\])?\s*$", line)
        if not match:
            continue
        name = match.group("name").strip()
        if name:
            section.append(
                Node(
                    id=int(match.group("id")),
                    name=name,
                    default=match.group("default") == "*",
                )
            )

    return outputs, inputs


def get_nodes():
    return parse_status(run(["wpctl", "status"]).stdout)


def is_muted(node_id):
    result = run(["wpctl", "get-volume", str(node_id)], check=False)
    return "MUTED" in result.stdout


def set_muted(node_id, muted):
    run(["wpctl", "set-mute", str(node_id), "1" if muted else "0"])


def clipped(text, width):
    if width <= 0:
        return ""
    if len(text) <= width:
        return text
    if width == 1:
        return text[:1]
    return text[: width - 1] + "…"


def init_theme():
    curses.curs_set(0)
    curses.set_escdelay(25)
    curses.use_default_colors()
    if curses.COLORS >= 256:
        # Match btop's gruvbox_dark theme: muted body text, cream titles,
        # yellow selection, green state, and an almost-black background.
        curses.init_pair(1, 248, 234)
        curses.init_pair(2, 214, 235)
        curses.init_pair(3, 223, 234)
        curses.init_pair(4, 142, 234)
        curses.init_pair(5, 172, 234)
        curses.init_pair(7, 175, 234)
    else:
        curses.init_pair(1, curses.COLOR_WHITE, curses.COLOR_BLACK)
        curses.init_pair(2, curses.COLOR_BLACK, curses.COLOR_BLUE)
        curses.init_pair(3, curses.COLOR_MAGENTA, curses.COLOR_BLACK)
        curses.init_pair(4, curses.COLOR_BLACK, curses.COLOR_GREEN)
        curses.init_pair(5, curses.COLOR_WHITE, curses.COLOR_BLACK)
        curses.init_pair(7, curses.COLOR_MAGENTA, curses.COLOR_BLACK)


# Left-hand lists are numbered and right-hand lists are lettered, so a key never
# changes meaning because the other list grew.
DIGITS = "1234567890"
LETTERS = "abcde"
KEY_ENTER = (curses.KEY_ENTER, 10, 13, ord(" "))


class Pane:
    def __init__(self, title, keys, empty="Nothing found"):
        self.title = title
        self.keys = keys
        self.empty = empty
        self.items = []
        self.index = 0

    @property
    def selected(self):
        return self.items[self.index] if self.items else None

    def set_items(self, items):
        previous = self.selected.id if self.items else None
        self.items = list(items)
        ids = [item.id for item in self.items]
        if previous in ids:
            self.index = ids.index(previous)
        else:
            self.index = next((i for i, item in enumerate(self.items) if item.default), 0)

    def key_for(self, index):
        return self.keys[index] if index < len(self.keys) else " "

    def index_for(self, character):
        index = self.keys.find(character)
        return index if 0 <= index < len(self.items) else None


class Menu:
    title = ""
    help_text = ""
    status = ""

    def __init__(self, screen):
        self.screen = screen
        self.panes = []
        self.focus = 0
        self.running = True
        self.hits = []
        self.results = queue.Queue()
        self.scanning = False
        self.setup()

    def setup(self):
        raise NotImplementedError

    def pick(self, pane):
        raise NotImplementedError

    def buttons(self):
        """Return (key, label, action) for each button."""
        return ()

    def moved(self):
        """Called when the highlighted item changes."""

    def escape(self):
        self.running = False

    # Drawing

    def add(self, y, x, text, style=0):
        height, width = self.screen.getmaxyx()
        if y < 0 or y >= height or x < 0 or x >= width:
            return
        try:
            self.screen.addstr(y, x, clipped(text, width - x), style)
        except curses.error:
            pass

    def draw_pane(self, y, x, height, width, pane, focused):
        if height < 3 or width < 5:
            return
        border_style = curses.color_pair(3 if focused else 1)
        self.add(y, x, "╭" + "─" * (width - 2) + "╮", border_style)
        for row in range(y + 1, y + height - 1):
            self.add(row, x, "│", border_style)
            self.add(row, x + width - 1, "│", border_style)
        self.add(y + height - 1, x, "╰" + "─" * (width - 2) + "╯", border_style)
        self.add(y, x + 2, f" {pane.title} ", curses.color_pair(3) | curses.A_BOLD)

        visible = max(0, height - 2)
        start = max(0, pane.index - visible + 1)
        for row, item in enumerate(pane.items[start : start + visible], start=y + 1):
            index = start + row - y - 1
            marker = "●" if item.default else "○"
            label = f" {pane.key_for(index)}  {marker} {item.name}"
            chosen = focused and index == pane.index
            style = curses.color_pair(4 if item.default else 1)
            if chosen:
                style = curses.color_pair(2) | curses.A_BOLD
            self.add(row, x + 1, clipped(label, width - 2).ljust(width - 2), style)
            if not chosen:
                self.add(row, x + 2, pane.key_for(index), curses.color_pair(5) | curses.A_BOLD)
            self.hits.append((row, x + 1, x + width - 1, lambda p=pane, i=index: self.choose(p, i)))

        if not pane.items:
            self.add(y + 1, x + 2, pane.empty, curses.color_pair(1))

    def draw(self):
        self.screen.erase()
        self.hits = []
        height, width = self.screen.getmaxyx()
        self.screen.bkgd(" ", curses.color_pair(1))
        if height < 13 or width < 62:
            self.add(1, 2, "This menu needs a 62 x 13 terminal.", curses.A_BOLD)
            self.add(3, 2, "Resize this window, or press q to quit.")
            self.screen.refresh()
            return

        title = f" {self.title} "
        self.add(1, max(0, (width - len(title)) // 2), title, curses.A_BOLD | curses.color_pair(7))

        gap = 2
        pane_width = (width - 4 - gap * (len(self.panes) - 1)) // len(self.panes)
        for number, pane in enumerate(self.panes):
            self.draw_pane(3, 2 + number * (pane_width + gap), height - 9, pane_width, pane, self.focus == number)

        buttons = self.buttons()
        x = max(2, (width - sum(len(label) + 8 for _, label, _ in buttons) + 2) // 2)
        for number, (key, label, action) in enumerate(buttons, start=len(self.panes)):
            focused = self.focus == number
            style = curses.color_pair(2 if focused else 1) | (curses.A_BOLD if focused else 0)
            text = f" {key}  {label} "
            self.add(height - 5, x, text, style)
            if not focused:
                self.add(height - 5, x + 1, key, curses.color_pair(5) | curses.A_BOLD)
            self.hits.append((height - 5, x, x + len(text), action))
            x += len(text) + 3

        self.add(height - 3, 2, clipped(self.status, width - 4), curses.color_pair(1))
        self.add(height - 1, max(0, (width - len(self.help_text)) // 2), self.help_text, curses.color_pair(5))
        self.screen.refresh()

    # Input

    def choose(self, pane, index):
        self.focus = self.panes.index(pane)
        if index != pane.index:
            pane.index = index
            self.moved()
        self.pick(pane)

    def click(self):
        try:
            _, x, y, _, _ = curses.getmouse()
        except curses.error:
            return
        for row, left, right, action in self.hits:
            if y == row and left <= x < right:
                action()
                return

    def handle(self, key):
        buttons = self.buttons()
        stops = len(self.panes) + len(buttons)
        if key == 27:
            self.escape()
        elif key == ord("q"):
            self.running = False
        elif key == curses.KEY_MOUSE:
            self.click()
        elif key in (curses.KEY_LEFT, curses.KEY_BTAB):
            self.focus = (self.focus - 1) % stops
        elif key in (curses.KEY_RIGHT, 9):
            self.focus = (self.focus + 1) % stops
        elif key in (curses.KEY_UP, curses.KEY_DOWN):
            if self.focus < len(self.panes) and self.panes[self.focus].items:
                pane = self.panes[self.focus]
                pane.index = (pane.index + (1 if key == curses.KEY_DOWN else -1)) % len(pane.items)
                self.moved()
        elif key in KEY_ENTER:
            if self.focus < len(self.panes):
                self.pick(self.panes[self.focus])
            else:
                buttons[self.focus - len(self.panes)][2]()
        elif 0 < key < 128:
            for pane in self.panes:
                index = pane.index_for(chr(key))
                if index is not None:
                    self.choose(pane, index)
                    return
            for shortcut, _, action in buttons:
                if chr(key) == shortcut:
                    action()
                    return

    def loop(self):
        init_theme()
        self.screen.keypad(True)
        self.screen.timeout(150)
        curses.mousemask(curses.BUTTON1_PRESSED | curses.BUTTON1_CLICKED)
        curses.mouseinterval(0)
        while self.running:
            try:
                while True:
                    self.results.get_nowait()()
            except queue.Empty:
                pass
            self.draw()
            key = self.screen.getch()
            if key != -1:
                self.handle(key)

    # Work

    def in_background(self, work, done):
        """Run work off the UI thread, then call done(result) on it."""
        def target():
            result = work()
            self.results.put(lambda: done(result))
        threading.Thread(target=target, daemon=True).start()

    def hand_off(self, kind, target, label, secret=None):
        """Finish the change in a detached process and close the menu now."""
        process = subprocess.Popen(
            [sys.executable, str(Path(__file__).resolve()), "apply", kind, target, label],
            stdin=subprocess.PIPE,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
            text=True,
        )
        process.stdin.write(secret or "")
        process.stdin.close()
        self.running = False


class AudioSelect(Menu):
    title = "Audio devices"
    help_text = "1-9 output   a-e input   ↑/↓ highlight   Enter switch   Esc close"
    status = "Press a number or letter to switch. Tests use the highlighted devices."

    def setup(self):
        self.outputs = Pane("Outputs", DIGITS, "No devices found")
        self.inputs = Pane("Inputs", LETTERS, "No devices found")
        self.panes = [self.outputs, self.inputs]
        self.refresh_nodes()

    def refresh_nodes(self):
        outputs, inputs = get_nodes()
        self.outputs.set_items(outputs)
        self.inputs.set_items(inputs)

    def buttons(self):
        return (
            ("t", "Test output", self.test_output),
            ("m", "Test microphone", self.test_microphone),
            ("r", "Refresh", self.refresh_nodes),
        )

    def pick(self, pane):
        node = pane.selected
        if node is None:
            self.status = "No device is available in this section."
            return
        try:
            run(["wpctl", "set-default", str(node.id)])
        except subprocess.CalledProcessError as error:
            self.status = f"Could not select device: {error.stderr.strip()}"
            return
        notify("Audio output" if pane is self.outputs else "Audio input", node.name)
        self.running = False

    def with_unmuted(self, nodes, action):
        muted = {node.id: is_muted(node.id) for node in nodes if node is not None}
        try:
            for node_id, was_muted in muted.items():
                if was_muted:
                    set_muted(node_id, False)
            action()
        finally:
            for node_id, was_muted in muted.items():
                if was_muted:
                    set_muted(node_id, True)

    def test_output(self):
        output = self.outputs.selected
        if output is None:
            self.status = "Choose an output first."
            return
        if not TEST_TRACK.is_file():
            self.status = f"Test track is missing: {TEST_TRACK}"
            return

        self.status = f"Playing 5 seconds on {output.name}…"
        self.draw()
        try:
            with tempfile.TemporaryDirectory(prefix="audio-select-") as temp_dir:
                clip = Path(temp_dir) / "test-output.wav"
                run(
                    [
                        "ffmpeg", "-nostdin", "-loglevel", "error", "-y",
                        "-ss", str(TEST_TRACK_START), "-i", str(TEST_TRACK),
                        "-t", str(TEST_SECONDS), "-vn", "-ac", "2", "-ar", "48000",
                        "-c:a", "pcm_s16le", str(clip),
                    ]
                )
                self.with_unmuted(
                    [output],
                    lambda: run(["pw-play", "--target", str(output.id), str(clip)]),
                )
            self.status = f"Output test finished on {output.name}."
        except subprocess.CalledProcessError as error:
            self.status = f"Output test failed: {error.stderr.strip()}"

    def test_microphone(self):
        source = self.inputs.selected
        output = self.outputs.selected
        if source is None or output is None:
            self.status = "Choose both an input and an output first."
            return

        self.status = f"Recording {source.name} for 5 seconds…"
        self.draw()
        try:
            with tempfile.TemporaryDirectory(prefix="audio-select-") as temp_dir:
                recording = Path(temp_dir) / "microphone-test.wav"

                def record():
                    result = run(
                        [
                            "pw-record", "--target", str(source.id),
                            "--rate", "48000", "--channels", "2",
                            "--sample-count", str(TEST_FRAMES), str(recording),
                        ],
                        check=False,
                    )
                    # pw-record 1.6 writes a complete file but returns 1 when it
                    # stops at --sample-count. Validate the recording itself.
                    if not recording.is_file() or recording.stat().st_size <= 44:
                        raise RuntimeError(result.stderr.strip() or "no audio was recorded")

                self.with_unmuted([source], record)
                self.status = f"Playing the recording on {output.name}…"
                self.draw()
                self.with_unmuted(
                    [output],
                    lambda: run(["pw-play", "--target", str(output.id), str(recording)]),
                )
            self.status = "Microphone test finished."
        except (subprocess.CalledProcessError, RuntimeError) as error:
            detail = error.stderr.strip() if isinstance(error, subprocess.CalledProcessError) else str(error)
            self.status = f"Microphone test failed: {detail}"


class NetworkSelect(Menu):
    title = "Network connections"
    help_text = "1-9 Wi-Fi   a-e VPN   ↑/↓ highlight   Enter connect   Esc close"
    status = "Press a number to connect, or a letter to toggle a VPN."

    def setup(self):
        self.wifi = Pane("Wi-Fi", DIGITS, "No networks found")
        self.vpns = Pane("VPNs", LETTERS, "No VPN profiles")
        self.panes = [self.wifi, self.vpns]
        self.refresh_networks()
        # Show NetworkManager's cached list at once and refresh it behind the menu.
        self.scan(quiet=True)

    def refresh_networks(self):
        self.enabled = wifi_radio_enabled()
        wifi, vpns = get_networks()
        self.wifi.set_items(wifi)
        self.vpns.set_items(vpns)

    def buttons(self):
        return (
            ("r", "Rescan", self.scan),
            ("o", "Wi-Fi off" if self.enabled else "Wi-Fi on", self.toggle_radio),
        )

    def scan(self, quiet=False):
        if self.scanning or not self.enabled:
            return
        self.scanning = True
        self.wifi.title = "Wi-Fi · scanning"

        def work():
            try:
                return get_networks(rescan=True)[0]
            except subprocess.CalledProcessError as error:
                return error

        def done(result):
            self.scanning = False
            self.wifi.title = "Wi-Fi"
            if isinstance(result, subprocess.CalledProcessError):
                if not quiet:
                    self.status = f"Scan failed: {result.stderr.strip()}"
                return
            self.wifi.set_items(merge_networks(self.wifi.items, result))
            if not quiet:
                self.status = "Wi-Fi scan finished."

        self.in_background(work, done)

    def toggle_radio(self):
        target = "off" if self.enabled else "on"
        result = run(["nmcli", "radio", "wifi", target], check=False)
        if result.returncode != 0:
            self.status = result.stderr.strip() or f"Could not turn Wi-Fi {target}."
            return
        self.refresh_networks()
        self.status = f"Wi-Fi turned {target}."
        self.scan(quiet=True)
        refresh_bar(NETWORK_SIGNAL)

    def pick(self, pane):
        if pane is self.wifi:
            self.connect_wifi()
        else:
            self.toggle_vpn()

    def prompt_password(self, ssid):
        password = []
        curses.curs_set(1)
        self.screen.timeout(-1)
        try:
            while True:
                height, width = self.screen.getmaxyx()
                prompt = f"Password for {ssid}: " + "•" * len(password)
                self.add(height - 3, 2, " " * max(0, width - 4), curses.color_pair(1))
                self.add(height - 3, 2, clipped(prompt, width - 4), curses.color_pair(1))
                self.screen.move(height - 3, min(width - 2, 2 + len(prompt)))
                self.screen.refresh()
                key = self.screen.get_wch()
                if key in ("\n", "\r"):
                    return "".join(password)
                if key == "\x1b":
                    return None
                if key in (curses.KEY_BACKSPACE, "\b", "\x7f"):
                    if password:
                        password.pop()
                elif isinstance(key, str) and key.isprintable():
                    password.append(key)
        finally:
            self.screen.timeout(150)
            curses.curs_set(0)

    def connect_wifi(self):
        network = self.wifi.selected
        if network is None:
            self.status = "No Wi-Fi network is available."
        elif network.active:
            self.running = False
        elif network.profile_uuid:
            self.hand_off("wifi", network.profile_uuid, network.ssid)
        elif not network.security or network.security == "--" or "OWE" in network.security:
            self.hand_off("wifi-new", network.ssid, network.ssid)
        elif "802.1X" in network.security:
            self.status = "This enterprise network needs a saved NetworkManager profile."
        else:
            self.draw()
            password = self.prompt_password(network.ssid)
            if password:
                self.hand_off("wifi-new", network.ssid, network.ssid, password + "\n")
            else:
                self.status = "Connection cancelled."

    def toggle_vpn(self):
        vpn = self.vpns.selected
        if vpn is None:
            self.status = "No VPN profiles are configured."
        elif vpn.nm_unmanaged:
            state = "up" if vpn.active else "down"
            self.status = (
                f"{vpn.profile_name} is {state}. NixOS manages it, so middle-click "
                "the network icon to toggle it."
            )
        else:
            self.hand_off("vpn-down" if vpn.active else "vpn-up", vpn.uuid, vpn.profile_name)


class BluetoothSelect(Menu):
    title = "Bluetooth devices"
    help_text = "1-9 connect/disconnect   ↑/↓ highlight   Enter connect   Esc close"
    status = "Press a number to connect or disconnect. New devices are paired first."

    def setup(self):
        self.devices = Pane("Devices", DIGITS, "No devices found")
        self.panes = [self.devices]
        self.pending_forget = None
        self.refresh_devices()

    def refresh_devices(self):
        self.powered = bluetooth_powered()
        self.devices.set_items(get_bluetooth_devices() if self.powered else [])
        self.devices.empty = "No devices found" if self.powered else "Bluetooth is off. Press o to turn it on."

    def buttons(self):
        trusted = self.devices.selected and self.devices.selected.trusted
        return (
            ("r", "Scan", self.scan),
            ("t", "Untrust" if trusted else "Trust", self.toggle_trust),
            ("x", "Forget", self.forget),
            ("o", "Bluetooth off" if self.powered else "Bluetooth on", self.toggle_power),
        )

    def moved(self):
        self.pending_forget = None

    def pick(self, pane):
        device = pane.selected
        if device is None:
            self.status = "No Bluetooth device is selected."
        elif device.connected:
            self.hand_off("bluetooth-disconnect", device.address, device.alias)
        elif device.paired:
            self.hand_off("bluetooth-connect", device.address, device.alias)
        else:
            self.hand_off("bluetooth-pair", device.address, device.alias)

    def device_action(self, command, success):
        device = self.devices.selected
        result = run(["bluetoothctl", command, device.address], check=False)
        if result.returncode == 0 and "Failed" not in result.stdout:
            self.refresh_devices()
            self.status = f"{success} {device.alias}."
        else:
            self.status = result.stderr.strip() or result.stdout.strip() or f"Could not {command} device."

    def toggle_trust(self):
        device = self.devices.selected
        if device is None:
            self.status = "No Bluetooth device is selected."
        elif device.trusted:
            self.device_action("untrust", "Untrusted")
        else:
            self.device_action("trust", "Trusted")

    def forget(self):
        device = self.devices.selected
        if device is None:
            self.status = "No Bluetooth device is selected."
        elif self.pending_forget != device.address:
            self.pending_forget = device.address
            self.status = f"Press x again to forget {device.alias}."
        else:
            self.pending_forget = None
            self.device_action("remove", "Forgot")

    def toggle_power(self):
        target = "off" if self.powered else "on"
        result = run(["bluetoothctl", "power", target], check=False)
        self.refresh_devices()
        self.status = f"Bluetooth turned {target}." if result.returncode == 0 else result.stderr.strip()
        refresh_bar(BLUETOOTH_SIGNAL)

    def scan(self):
        if self.scanning:
            return
        if not self.powered:
            self.status = "Turn Bluetooth on before scanning."
            return
        self.scanning = True
        self.status = "Scanning for 5 seconds…"

        def done(_):
            self.scanning = False
            self.refresh_devices()
            self.status = "Bluetooth scan finished."

        self.in_background(
            lambda: run(["bluetoothctl", "--timeout", "5", "scan", "on"], check=False), done
        )


class PowerSelect(Menu):
    title = "Session and power"
    help_text = "1-6 choose, again to confirm   ↑/↓ highlight   Enter choose   Esc cancel"
    status = "Press a number to choose an action."

    def setup(self):
        self.actions = Pane("Actions", DIGITS)
        self.actions.set_items(POWER_ACTIONS)
        self.panes = [self.actions]
        self.pending = None

    def moved(self):
        self.pending = None

    def escape(self):
        if self.pending:
            self.pending = None
            self.status = "Power action cancelled."
        else:
            self.running = False

    def pick(self, pane):
        action = pane.selected
        if action.confirm and self.pending != action.id:
            self.pending = action.id
            self.status = f"Press {pane.key_for(pane.index)} or Enter again to {action.name.lower()}."
            return
        self.running = False
        curses.endwin()
        subprocess.Popen(action.command, stdin=subprocess.DEVNULL, start_new_session=True)


# Detached half of the menus: runs after the popup has closed.


def notify(title, body, *, replaces=None, failed=False):
    command = ["notify-send", "--print-id", "--app-name", "Controls", "--expire-time", "8000" if failed else "2500"]
    if replaces:
        command += ["--replace-id", replaces]
    try:
        return run(command + [title, body], check=False).stdout.strip() or None
    except OSError:
        return None


def refresh_bar(signal_number):
    run(["pkill", f"-RTMIN+{signal_number}", "-x", "waybar|.waybar-wrapped"], check=False)


def wifi_profile_uuids():
    return {row[1] for row in get_connection_rows() if row[2] == "802-11-wireless"}


def bluetooth(command, address, timeout):
    try:
        result = run(["bluetoothctl", command, address], check=False, timeout=timeout)
    except subprocess.TimeoutExpired:
        raise RuntimeError("The device did not respond.") from None
    if result.returncode != 0 or "Failed" in result.stdout:
        lines = (result.stderr.strip() or result.stdout.strip()).splitlines()
        raise RuntimeError(lines[-1] if lines else "The device did not respond.")


def apply_change(kind, target, label):
    is_bluetooth = kind.startswith("bluetooth")
    title = "Bluetooth" if is_bluetooth else "VPN" if kind.startswith("vpn") else "Wi-Fi"
    ending = kind in ("vpn-down", "bluetooth-disconnect")
    notice = notify(title, f"{'Disconnecting from' if ending else 'Connecting to'} {label}…")
    try:
        if kind == "wifi":
            run(["nmcli", "--wait", "30", "connection", "up", "uuid", target])
        elif kind == "wifi-new":
            before = wifi_profile_uuids()
            result = run(
                ["nmcli", "--ask", "--wait", "30", "device", "wifi", "connect", target],
                check=False,
                input_text=sys.stdin.read(),
            )
            if result.returncode != 0:
                # Drop the profile this attempt created. Otherwise a mistyped
                # password is saved and the network never asks for it again.
                for uuid in wifi_profile_uuids() - before:
                    run(["nmcli", "connection", "delete", "uuid", uuid], check=False)
                raise RuntimeError(result.stderr.strip() or result.stdout.strip())
        elif kind == "vpn-up":
            # Allow time for the CMU sign-in window and Duo.
            run(["nmcli", "--wait", "180", "connection", "up", "uuid", target])
        elif kind == "vpn-down":
            run(["nmcli", "--wait", "20", "connection", "down", "uuid", target])
        elif kind == "bluetooth-pair":
            bluetooth("pair", target, 40)
            bluetooth("trust", target, 10)
            bluetooth("connect", target, 30)
        elif kind == "bluetooth-connect":
            bluetooth("connect", target, 30)
        elif kind == "bluetooth-disconnect":
            bluetooth("disconnect", target, 15)
        else:
            raise RuntimeError(f"unknown change: {kind}")
    except (subprocess.CalledProcessError, RuntimeError) as error:
        detail = error.stderr.strip() if isinstance(error, subprocess.CalledProcessError) else str(error)
        notify(title, f"{label}: {detail}", replaces=notice, failed=True)
        return 1
    finally:
        refresh_bar(BLUETOOTH_SIGNAL if is_bluetooth else NETWORK_SIGNAL)
    notify(title, f"{'Disconnected from' if ending else 'Connected to'} {label}", replaces=notice)
    return 0


def self_test():
    sample = textwrap.dedent(
        """\
        Audio
         ├─ Sinks:
         │  *   61. Built-in Audio Analog Stereo        [vol: 0.48]
         │      81. Easy Effects Sink                   [vol: 1.00]
         ├─ Sources:
         │      62. Built-in Microphone                  [vol: 0.14]
         │  *  101. USB Microphone                      [vol: 1.00]
         └─ Streams:
        Video
        """
    )
    outputs, inputs = parse_status(sample)
    assert outputs == [
        Node(61, "Built-in Audio Analog Stereo", True),
        Node(81, "Easy Effects Sink", False),
    ]
    assert inputs == [
        Node(62, "Built-in Microphone", False),
        Node(101, "USB Microphone", True),
    ]
    assert split_nmcli(r"home\:office:uuid-1:wireguard::yes") == [
        "home:office", "uuid-1", "wireguard", "", "yes",
    ]
    wifi = parse_wifi_rows(
        " :Cafe:42:WPA2\n*:Home:77:WPA2\n :Home:31:WPA2\n",
        {"Home": "uuid-home"},
    )
    assert wifi == [
        WifiNetwork("Home", 77, "WPA2", True, "uuid-home"),
        WifiNetwork("Cafe", 42, "WPA2", False, None),
    ]
    assert parse_wifi_profiles("u1\nHome\n\nu2\nHome\n\nu3\nCafe\n", {"u1": False, "u2": True, "u3": False}) == {
        "Home": "u2", "Cafe": "u3",
    }
    saved = WifiNetwork("Library", 20, "WPA2", False, "uuid-library")
    assert sorted(wifi + [saved], key=wifi_order)[1] == saved
    rescanned = [WifiNetwork("Cafe", 90, "WPA2", False), saved]
    assert [(n.ssid, n.signal) for n in merge_networks(wifi, rescanned)] == [
        ("Home", 77), ("Cafe", 90), ("Library", 20),
    ]
    pane = Pane("Wi-Fi", DIGITS)
    pane.set_items(wifi)
    assert (pane.index_for("2"), pane.index_for("3"), pane.index_for("a")) == (1, None, None)
    bluetooth = parse_bluetooth_info(
        "AA:BB:CC:DD:EE:FF",
        "Alias: Headphones\nPaired: yes\nTrusted: yes\nConnected: no\nBlocked: no\nBattery Percentage: 0x4b (75)\n",
    )
    assert bluetooth == BluetoothDevice(
        "AA:BB:CC:DD:EE:FF", "Headphones", True, True, False, False, 75,
    )
    print("audio-select self-test passed")


def main():
    if sys.argv[1:2] == ["apply"]:
        sys.exit(apply_change(*sys.argv[2:5]))
    parser = argparse.ArgumentParser(description="Select audio, network, Bluetooth, and power controls")
    parser.add_argument(
        "mode", nargs="?", choices=("audio", "network", "bluetooth", "power", "cycle-output"), default="audio",
    )
    parser.add_argument("--dump", action="store_true", help="print detected items and exit")
    parser.add_argument("--self-test", action="store_true", help="run parser tests and exit")
    args = parser.parse_args()

    if args.self_test:
        self_test()
        return
    if args.mode == "cycle-output":
        outputs, _ = get_nodes()
        if outputs:
            current = next((i for i, node in enumerate(outputs) if node.default), -1)
            run(["wpctl", "set-default", str(outputs[(current + 1) % len(outputs)].id)])
        return
    if args.dump:
        if args.mode == "audio":
            outputs, inputs = get_nodes()
            groups = (("Outputs", outputs), ("Inputs", inputs))
        elif args.mode == "network":
            wifi, vpns = get_networks()
            groups = (("Wi-Fi", wifi), ("VPNs", vpns))
        elif args.mode == "bluetooth":
            groups = (("Bluetooth", get_bluetooth_devices()),)
        else:
            groups = (("Power", POWER_ACTIONS),)
        for label, nodes in groups:
            print(label)
            for node in nodes:
                print(f"  {'*' if node.default else ' '} {node.id}: {node.name}")
        return

    screen_class = {
        "audio": AudioSelect,
        "network": NetworkSelect,
        "bluetooth": BluetoothSelect,
        "power": PowerSelect,
    }[args.mode]
    curses.wrapper(lambda screen: screen_class(screen).loop())


if __name__ == "__main__":
    main()
