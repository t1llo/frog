#!/usr/bin/env python3
"""Launch the built app and check it against the budgets in docs/rebuild/architecture.md.

  launch to menu bar item  < 300 ms   (the app logs "Menu bar item after N ms", measured from the kernel's process start)
  memory at idle           < 80 MB    (physical footprint, as Activity Monitor shows it)
  CPU at idle              ~ 0 %      (< 1 % over the idle window)

It also checks the app starts as a menu bar accessory with no window, and that the embedded FrogInference XPC service
answers a ping (through a throwaway probe app, since an embedded service only answers the app that contains it).

Every launch uses a fresh temporary FROG_SUPPORT_DIR, so real settings are never read or written, and the app is always
killed at the end. Prints a table; exits non-zero when a check fails or an enforced budget is broken.

Usage: check-launch.py [path/to/App.app] [--launches N] [--idle SECONDS] [--advisory cpu,memory,launch] [--no-xpc]
"""
import argparse
import json
import os
import plistlib
import queue
import shutil
import signal
import statistics
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path

MAC = Path(__file__).resolve().parent.parent
BUDGET_LAUNCH_MS = 300.0
BUDGET_MEMORY_MB = 80.0
BUDGET_CPU_PERCENT = 1.0
LOG_SUBSYSTEM = "xyz.beffa.frog"
LAUNCH_MESSAGE = "Menu bar item after "

running: list[subprocess.Popen] = []


def kill_all() -> None:
    for process in running:
        if process.poll() is None:
            process.terminate()
            try:
                process.wait(timeout=3)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()
    running.clear()


def on_signal(number, _frame):
    kill_all()
    sys.exit(128 + number)


class LogWatcher:
    """`log stream` of Frog's subsystem, started before the app so the launch message is never missed. Info messages
    are not persisted, so `log show` afterwards would not see them."""

    def __init__(self, executable: Path):
        predicate = f'subsystem == "{LOG_SUBSYSTEM}" AND process == "{executable.name}"'
        self.process = subprocess.Popen(
            ["log", "stream", "--style", "ndjson", "--level", "info", "--predicate", predicate],
            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
        running.append(self.process)
        self.lines: "queue.Queue[dict]" = queue.Queue()
        self.ready = threading.Event()
        threading.Thread(target=self._read, daemon=True).start()
        # The first line is a "Filtering the log data" banner once the stream is attached.
        if not self.ready.wait(timeout=10):
            raise SystemExit("log stream did not start")
        time.sleep(0.3)

    def _read(self):
        for line in self.process.stdout:
            self.ready.set()
            line = line.strip()
            if line.startswith("{"):
                try:
                    self.lines.put(json.loads(line))
                except json.JSONDecodeError:
                    pass

    def wait_for(self, pid: int, prefix: str, timeout: float) -> str | None:
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            try:
                entry = self.lines.get(timeout=0.1)
            except queue.Empty:
                continue
            if entry.get("processID") == pid and entry.get("eventMessage", "").startswith(prefix):
                return entry["eventMessage"]
        return None

    def stop(self):
        if self.process.poll() is None:
            self.process.terminate()
            self.process.wait()


def launch(app: Path, executable: Path, support: Path) -> subprocess.Popen:
    environment = dict(os.environ, FROG_SUPPORT_DIR=str(support))
    process = subprocess.Popen([str(executable)], env=environment,
                               stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    running.append(process)
    return process


def stop(process: subprocess.Popen):
    if process.poll() is None:
        process.terminate()
        try:
            process.wait(timeout=5)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()
    if process in running:
        running.remove(process)


def footprint_mb(pid: int) -> float | None:
    """Physical footprint (dirty + compressed memory), the number Activity Monitor shows. Falls back to RSS."""
    result = subprocess.run(["footprint", "-p", str(pid)], capture_output=True, text=True)
    for line in result.stdout.splitlines():
        if "Footprint:" in line:
            value, unit = line.split("Footprint:")[1].split("(")[0].split()
            scale = {"B": 1 / 1024 / 1024, "KB": 1 / 1024, "MB": 1, "GB": 1024}[unit]
            return float(value) * scale
    rss = subprocess.run(["ps", "-o", "rss=", "-p", str(pid)], capture_output=True, text=True).stdout.strip()
    return int(rss) / 1024 if rss else None


def cpu_seconds(pid: int) -> float:
    """User + system CPU time of the process, from ps (10 ms resolution)."""
    text = subprocess.run(["ps", "-o", "time=", "-p", str(pid)], capture_output=True, text=True).stdout.strip()
    if not text:
        raise SystemExit("The app exited while it was measured.")
    seconds = 0.0
    for part in text.split(":"):
        seconds = seconds * 60 + float(part)
    return seconds


def activation_state(pid: int) -> dict:
    """Activation policy (1 = accessory) and the number of normal windows on screen. Needs no permissions."""
    probe = f"""
ObjC.import('AppKit'); ObjC.import('CoreGraphics');
const app = $.NSRunningApplication.runningApplicationWithProcessIdentifier({pid});
const windows = ObjC.deepUnwrap(ObjC.castRefToObject($.CGWindowListCopyWindowInfo($.kCGWindowListOptionOnScreenOnly, $.kCGNullWindowID)));
JSON.stringify({{policy: Number(app.activationPolicy),
    windows: windows.filter(w => w.kCGWindowOwnerPID === {pid} && w.kCGWindowLayer === 0).length}});
"""
    result = subprocess.run(["osascript", "-l", "JavaScript", "-e", probe], capture_output=True, text=True, timeout=15)
    if result.returncode != 0:
        return {"error": result.stderr.strip()}
    return json.loads(result.stdout)


def ping_service(app: Path, scratch: Path) -> dict:
    """Builds Probe.app around a copy of the app's FrogInference.xpc and pings it over XPC."""
    service = app / "Contents/XPCServices/FrogInference.xpc"
    if not service.is_dir():
        return {"ok": False, "error": "FrogInference.xpc is missing"}
    with (service / "Contents/Info.plist").open("rb") as file:
        name = plistlib.load(file)["CFBundleIdentifier"]
    probe = scratch / "Probe.app"
    (probe / "Contents/MacOS").mkdir(parents=True)
    (probe / "Contents/XPCServices").mkdir()
    shutil.copytree(service, probe / "Contents/XPCServices/FrogInference.xpc", symlinks=True)
    with (probe / "Contents/Info.plist").open("wb") as file:
        plistlib.dump({"CFBundleIdentifier": "xyz.beffa.frog.probe", "CFBundleExecutable": "probe",
                       "CFBundlePackageType": "APPL", "LSUIElement": True}, file)
    compiled = subprocess.run(["swiftc", "-O", "-o", str(probe / "Contents/MacOS/probe"),
                               str(MAC / "scripts/xpc-probe.swift")], capture_output=True, text=True)
    if compiled.returncode != 0:
        return {"ok": False, "error": "probe did not compile: " + compiled.stderr[-500:]}
    subprocess.run(["codesign", "--force", "--sign", "-", str(probe)], check=True, capture_output=True)
    try:
        result = subprocess.run([str(probe / "Contents/MacOS/probe"), name], capture_output=True, text=True, timeout=20)
    except subprocess.TimeoutExpired:
        return {"ok": False, "error": "no answer within 20 s"}
    try:
        return json.loads(result.stdout.strip().splitlines()[-1])
    except (IndexError, json.JSONDecodeError):
        return {"ok": False, "error": (result.stdout + result.stderr).strip()[-500:]}


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("app", nargs="?", default=str(MAC / "dist/Frog Next.app"))
    parser.add_argument("--launches", type=int, default=3,
                        help="launches to time; the budget applies to the median of the warm ones (default 3)")
    parser.add_argument("--settle", type=float, default=3, help="seconds after launch before idle is measured")
    parser.add_argument("--idle", type=float, default=5, help="seconds of idle CPU measurement (default 5)")
    parser.add_argument("--advisory", default="", help="comma-separated budgets to report without failing: "
                        "launch, memory, cpu (for noisy CI runners)")
    parser.add_argument("--no-xpc", action="store_true", help="skip the XPC service ping")
    options = parser.parse_args()
    advisory = {name.strip() for name in options.advisory.split(",") if name.strip()}

    signal.signal(signal.SIGINT, on_signal)
    signal.signal(signal.SIGTERM, on_signal)

    app = Path(options.app).resolve()
    with (app / "Contents/Info.plist").open("rb") as file:
        info = plistlib.load(file)
    executable = app / "Contents/MacOS" / info["CFBundleExecutable"]
    failures: list[str] = []
    rows: list[tuple[str, str, str, str]] = []

    def check(name: str, key: str | None, value: float | None, budget: float, unit: str, shown: str):
        if value is None:
            rows.append((name, "not measured", f"< {budget:g} {unit}", "FAIL"))
            failures.append(f"{name} was not measured")
            return
        ok = value < budget
        status = "ok" if ok else ("over (advisory)" if key in advisory else "FAIL")
        rows.append((name, shown, f"< {budget:g} {unit}", status))
        if not ok and key not in advisory:
            failures.append(f"{name} {shown} is over its budget of {budget:g} {unit}")

    if info.get("LSUIElement") is not True:
        failures.append("Info.plist must set LSUIElement, so Frog runs in the menu bar only")

    with tempfile.TemporaryDirectory(prefix="frog-launch-") as directory:
        scratch = Path(directory)
        watcher = LogWatcher(executable)
        try:
            launches: list[float] = []
            process = None
            for index in range(max(1, options.launches)):
                support = scratch / f"support-{index}"
                support.mkdir()
                process = launch(app, executable, support)
                message = watcher.wait_for(process.pid, LAUNCH_MESSAGE, timeout=15)
                if process.poll() is not None:
                    failures.append(f"the app exited during startup with status {process.returncode}")
                    process = None
                    break
                if message is None:
                    failures.append("the app never logged its menu bar item (no 'Menu bar item after N ms' within 15 s)")
                    break
                launches.append(float(message[len(LAUNCH_MESSAGE):].split()[0]))
                if index < options.launches - 1:
                    stop(process)
                    process = None

            if launches:
                warm = launches[1:] if len(launches) >= 3 else launches
                median = statistics.median(warm)
                times = ", ".join(f"{value:g}" for value in launches)
                check("Launch to menu bar item", "launch", median, BUDGET_LAUNCH_MS, "ms",
                      f"{median:g} ms (runs: {times})")

            if process is not None:
                time.sleep(options.settle)
                state = activation_state(process.pid)
                if state.get("error"):
                    rows.append(("Menu bar only", "could not inspect", "accessory, no window", "skipped"))
                elif state != {"policy": 1, "windows": 0}:
                    rows.append(("Menu bar only", json.dumps(state), "accessory, no window", "FAIL"))
                    failures.append(f"the app did not start quietly in the menu bar: {state}")
                else:
                    rows.append(("Menu bar only", "accessory, no window", "accessory, no window", "ok"))

                memory = footprint_mb(process.pid)
                check("Memory at idle", "memory", memory, BUDGET_MEMORY_MB, "MB",
                      f"{memory:.1f} MB" if memory is not None else "")

                before, start = cpu_seconds(process.pid), time.monotonic()
                time.sleep(options.idle)
                after, elapsed = cpu_seconds(process.pid), time.monotonic() - start
                cpu = (after - before) / elapsed * 100
                check("CPU at idle", "cpu", cpu, BUDGET_CPU_PERCENT, "%",
                      f"{cpu:.2f} % over {elapsed:.1f} s")
                if process.poll() is not None:
                    failures.append(f"the app exited while idle with status {process.returncode}")
        finally:
            kill_all()
            watcher.stop()

        if not options.no_xpc:
            result = ping_service(app, scratch)
            if result.get("ok"):
                rows.append(("Inference XPC ping", f"{result['pingMs']:.2f} ms (first, with launch: "
                             f"{result['firstPingMs']:.0f} ms)", "answers", "ok"))
                rows.append(("Inference service memory", f"{result['footprint'] / 1048576:.1f} MB", "(no model)", "info"))
            else:
                rows.append(("Inference XPC ping", result.get("error", "no answer")[:60], "answers", "FAIL"))
                failures.append(f"the FrogInference XPC service did not answer: {result.get('error')}")

    widths = [max(len(row[column]) for row in rows + [("Check", "Measured", "Budget", "Result")]) for column in range(4)]
    print(f"\n{app.name}")
    for row in [("Check", "Measured", "Budget", "Result"), tuple("-" * width for width in widths)] + rows:
        print("  ".join(cell.ljust(width) for cell, width in zip(row, widths)))
    print()
    if failures:
        for failure in failures:
            print(f"FAIL: {failure}", file=sys.stderr)
        return 1
    print("PASS: every check passed" + (f" (advisory: {', '.join(sorted(advisory))})" if advisory else ""))
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    finally:
        kill_all()
