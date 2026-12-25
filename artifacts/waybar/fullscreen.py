import json
import os
from pathlib import Path
import select
import signal
import socket
import subprocess
import tempfile


def hyprland_state(command):
    return json.loads(subprocess.check_output(["hyprctl", "-j", command]))


def fullscreen_outputs(monitors, clients):
    fullscreen_workspaces = {
        window["workspace"]["name"]
        for window in clients
        if window["mapped"] and not window["hidden"] and window["fullscreen"] & 2
    }
    return {
        monitor["name"]
        for monitor in monitors
        if any(
            (monitor.get(key) or {}).get("name") in fullscreen_workspaces
            for key in ("activeWorkspace", "specialWorkspace")
        )
    }


def waybar_pids():
    return {
        layer["pid"]
        for monitor in hyprland_state("layers").values()
        for layers in monitor["levels"].values()
        for layer in layers
        if layer["namespace"] == "waybar"
    }


def run(socket_path, config_dir, runtime_dir):
    bars = {}
    with socket.socket(socket.AF_UNIX) as events, tempfile.TemporaryDirectory(
        prefix="waybar-", dir=runtime_dir
    ) as temp_dir:
        events.connect(str(socket_path))
        try:
            while True:
                monitors = hyprland_state("monitors")
                outputs = {monitor["name"] for monitor in monitors}
                hidden_outputs = fullscreen_outputs(monitors, hyprland_state("clients"))
                for output in bars.keys() - outputs:
                    process, _ = bars.pop(output)
                    process.terminate()
                    process.wait()

                pending = False
                visible_pids = None
                for output in outputs:
                    hidden = output in hidden_outputs
                    process, was_hidden = bars.get(output, (None, False))
                    if process is None or process.poll() is not None:
                        if hidden:
                            continue
                        config = Path(temp_dir) / (output + ".json")
                        config.write_text(json.dumps({
                            "output": output,
                            "include": str(config_dir / "config.jsonc"),
                            "on-sigusr1": "hide",
                            "on-sigusr2": "show",
                        }))
                        process = subprocess.Popen([
                            "waybar", "-c", str(config), "-s",
                            str(config_dir / "style.css"),
                        ])
                        bars[output] = process, False
                    elif hidden != was_hidden:
                        if hidden:
                            # Wait until Waybar has created its layer before signaling it.
                            if visible_pids is None:
                                visible_pids = waybar_pids()
                            if process.pid not in visible_pids:
                                pending = True
                                continue
                        process.send_signal(signal.SIGUSR1 if hidden else signal.SIGUSR2)
                        bars[output] = process, hidden

                ready, _, _ = select.select([events], [], [], 0.2 if pending else 2)
                if ready and not events.recv(65536):
                    break
        finally:
            for process, _ in bars.values():
                process.terminate()
            for process, _ in bars.values():
                process.wait()


if __name__ == "__main__":
    runtime_dir = Path(os.environ["XDG_RUNTIME_DIR"])
    config_home = Path(os.environ.get("XDG_CONFIG_HOME", Path.home() / ".config"))
    socket_path = runtime_dir / "hypr" / os.environ["HYPRLAND_INSTANCE_SIGNATURE"] / ".socket2.sock"
    signal.signal(signal.SIGTERM, lambda *_: exit())
    run(socket_path, config_home / "waybar", runtime_dir)
