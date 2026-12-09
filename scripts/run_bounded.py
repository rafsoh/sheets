#!/usr/bin/env python3
"""Run a command, then make sure it is actually gone.

GitHub Actions waits for every process a step starts. xcodebuild's upload
leaves altool running after it prints "Upload succeeded", and the job then
sits in "Complete job" until the workflow timeout. This process reads the
command through a pseudo-terminal (so the success line is not stuck in a
block buffer), kills the process tree when the command exits or the success
line appears, and optionally killall's daemons that reparent themselves.
"""

from __future__ import annotations

import argparse
import errno
import os
import pty
import select
import signal
import subprocess
import sys
import tempfile
import termios
import time


def _descendants(pid: int) -> list[int]:
    try:
        out = subprocess.check_output(["ps", "-ax", "-o", "pid=,ppid="], text=True)
    except (OSError, subprocess.CalledProcessError):
        return []
    children: dict[int, list[int]] = {}
    for line in out.splitlines():
        parts = line.split()
        if len(parts) != 2 or not parts[0].isdigit() or not parts[1].isdigit():
            continue
        child, parent = int(parts[0]), int(parts[1])
        children.setdefault(parent, []).append(child)
    order = [pid]
    index = 0
    while index < len(order):
        order.extend(children.get(order[index], []))
        index += 1
    return order


def kill_tree(pid: int) -> None:
    """Signal pid and every process still parented under it. Leaves first."""
    if pid <= 0:
        return
    order = _descendants(pid)
    for sig in (signal.SIGTERM, signal.SIGKILL):
        for victim in reversed(order):
            try:
                os.kill(victim, sig)
            except OSError:
                pass
        if sig == signal.SIGTERM:
            deadline = time.time() + 3
            while time.time() < deadline:
                if all(_dead(victim) for victim in order):
                    return
                time.sleep(0.1)


def _dead(pid: int) -> bool:
    try:
        os.kill(pid, 0)
    except OSError as exc:
        return exc.errno != errno.EPERM
    return False


def reap(names: list[str]) -> None:
    for name in names:
        subprocess.run(["killall", name], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)


def _read_pty(fd: int) -> bytes:
    try:
        return os.read(fd, 65536)
    except OSError as exc:
        if exc.errno in (errno.EIO, errno.EBADF):
            return b""
        raise


def run_command(
    command: list[str],
    log_path: str,
    timeout: int,
    label: str,
    success_marker: str = "",
    require_marker: bool = False,
    grace: int = 15,
    reap_names: list[str] | None = None,
    heartbeat: int = 30,
) -> int:
    if timeout < 1:
        raise ValueError("timeout must be positive")
    if not command:
        raise ValueError("command is missing")
    os.makedirs(os.path.dirname(os.path.abspath(log_path)) or ".", exist_ok=True)
    reap_names = list(reap_names or [])
    marker = success_marker.encode()
    state = {"proc": None, "marker_seen": False, "master": None}

    def stop_children() -> None:
        proc = state["proc"]
        if proc is not None and proc.poll() is None:
            kill_tree(proc.pid)
        reap(reap_names)

    def on_signal(signum: int, _frame: object) -> None:
        stop_children()
        code = 0 if state["marker_seen"] else 128 + signum
        os._exit(code)

    signal.signal(signal.SIGTERM, on_signal)
    signal.signal(signal.SIGINT, on_signal)

    master, slave = pty.openpty()
    state["master"] = master
    attrs = termios.tcgetattr(slave)
    attrs[3] = attrs[3] & ~termios.ECHO
    termios.tcsetattr(slave, termios.TCSANOW, attrs)

    def become_session() -> None:
        os.setsid()
        try:
            import fcntl

            fcntl.ioctl(slave, termios.TIOCSCTTY, 0)
        except OSError:
            pass

    env = os.environ.copy()
    env["NSUnbufferedIO"] = "YES"
    proc = subprocess.Popen(
        command,
        stdin=slave,
        stdout=slave,
        stderr=slave,
        env=env,
        preexec_fn=become_session,
        close_fds=True,
    )
    os.close(slave)
    state["proc"] = proc
    started = time.time()
    last_beat = started
    grace_deadline = None
    seen = b""
    slave_open = True

    def absorb(chunk: bytes) -> None:
        nonlocal seen
        if not chunk:
            return
        log.write(chunk)
        log.flush()
        overlap = max(len(marker), 1)
        seen = (seen + chunk)[-overlap - len(chunk) :]
        if marker and marker in seen and not state["marker_seen"]:
            state["marker_seen"] = True
            print(f"{label} reported success. Waiting up to {grace}s for it to exit.", flush=True)

    try:
        with open(log_path, "wb") as log:
            while True:
                now = time.time()
                if state["marker_seen"] and grace_deadline is None:
                    grace_deadline = now + grace
                if grace_deadline is None and now - started > timeout:
                    print(f"{label} timed out after {timeout}s. Stopping it.", flush=True)
                    stop_children()
                    proc.wait(timeout=5)
                    return 124
                if now - last_beat >= heartbeat:
                    print(f"{label} still running ({int(now - started)}s).", flush=True)
                    last_beat = now

                if slave_open:
                    ready, _, _ = select.select([master], [], [], 0.5)
                    if ready:
                        chunk = _read_pty(master)
                        if chunk:
                            absorb(chunk)
                        else:
                            slave_open = False

                code = proc.poll()
                if grace_deadline is not None and (code is not None or time.time() >= grace_deadline):
                    stop_children()
                    try:
                        proc.wait(timeout=5)
                    except subprocess.TimeoutExpired:
                        kill_tree(proc.pid)
                        proc.wait(timeout=5)
                    print(f"{label} succeeded.", flush=True)
                    return 0

                if code is not None:
                    while slave_open:
                        ready, _, _ = select.select([master], [], [], 0.2)
                        if not ready:
                            break
                        chunk = _read_pty(master)
                        if not chunk:
                            break
                        absorb(chunk)
                    stop_children()
                    if require_marker and not state["marker_seen"]:
                        print(f"{label} finished without its success line.", flush=True)
                        return code if code != 0 else 1
                    return code
    finally:
        os.close(master)


def _self_test() -> None:
    exe = sys.executable
    with tempfile.TemporaryDirectory() as tmp:
        log = os.path.join(tmp, "out.log")

        code = run_command([exe, "-c", "import sys; sys.exit(0)"], log, 20, "exit0")
        if code != 0:
            raise SystemExit(f"exit 0 returned {code}")

        code = run_command([exe, "-c", "import sys; sys.exit(3)"], log, 20, "exit3")
        if code != 3:
            raise SystemExit(f"exit 3 returned {code}")

        code = run_command(
            [exe, "-c", "print('nope', flush=True)"],
            log,
            20,
            "missing marker",
            success_marker="Upload succeeded",
            require_marker=True,
        )
        if code == 0:
            raise SystemExit("missing marker was treated as success")

        sleeper = "import time; print('Upload succeeded', flush=True); time.sleep(60)"
        started = time.time()
        code = run_command(
            [exe, "-c", sleeper],
            log,
            30,
            "marker",
            success_marker="Upload succeeded",
            require_marker=True,
            grace=1,
            heartbeat=60,
        )
        elapsed = time.time() - started
        if code != 0:
            raise SystemExit(f"marker run returned {code}")
        if elapsed > 15:
            raise SystemExit(f"marker run took {elapsed:.0f}s; the sleeper was not stopped")
        if _matching("time.sleep(60)"):
            raise SystemExit("sleeper was still running after the success line")

        parent = (
            "import subprocess, sys, time\n"
            "subprocess.Popen([sys.executable, '-c', 'import time; time.sleep(60)'])\n"
            "time.sleep(60)\n"
        )
        code = run_command([exe, "-c", parent], log, 2, "timeout", heartbeat=60)
        if code != 124:
            raise SystemExit(f"timeout returned {code}")
        deadline = time.time() + 5
        while _matching("time.sleep(60)") and time.time() < deadline:
            time.sleep(0.1)
        if _matching("time.sleep(60)"):
            raise SystemExit("timed out command left a child running")

    print("run_bounded ok")


def _matching(text: str) -> list[str]:
    out = subprocess.check_output(["ps", "-ax", "-o", "pid=,command="], text=True)
    return [line for line in out.splitlines() if text in line and "run_bounded.py" not in line]


def main(argv: list[str]) -> int:
    if argv and argv[0] == "--self-test":
        _self_test()
        return 0
    parser = argparse.ArgumentParser(description="Run a command and stop it when it is done.")
    parser.add_argument("--log", required=True)
    parser.add_argument("--timeout", type=int, required=True)
    parser.add_argument("--label", default="command")
    parser.add_argument("--success-marker", default="")
    parser.add_argument("--require-marker", action="store_true")
    parser.add_argument("--grace", type=int, default=15)
    parser.add_argument("--heartbeat", type=int, default=30)
    parser.add_argument("--reap", action="append", default=[])
    parser.add_argument("command", nargs=argparse.REMAINDER)
    args = parser.parse_args(argv)
    command = args.command
    if command and command[0] == "--":
        command = command[1:]
    if not command:
        parser.error("command is missing")
    return run_command(
        command,
        log_path=args.log,
        timeout=args.timeout,
        label=args.label,
        success_marker=args.success_marker,
        require_marker=args.require_marker,
        grace=args.grace,
        reap_names=args.reap,
        heartbeat=args.heartbeat,
    )


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
