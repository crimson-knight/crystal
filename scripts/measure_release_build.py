"""Samples the build process group, including the linker and codegen workers."""
import os
import signal
import subprocess
import sys
import time
from contextlib import suppress

LIMIT = 4_000_000_000


def group_bytes(rows, pid):
    """Counts only complete, nonnegative KiB readings from the build group."""
    total = 0
    for row in rows.splitlines():
        fields = row.split()
        if len(fields) == 2 and fields[0] == str(pid) and fields[1].isdecimal():
            total += int(fields[1]) * 1024
    return total


def sample(pid):
    rows = subprocess.check_output(["ps", "-axo", "pgid=,rss="], text=True)
    return group_bytes(rows, pid)


def monitor(build):
    peak = 0
    try:
        while build.poll() is None:
            try:
                rss = sample(build.pid)
            except (OSError, subprocess.CalledProcessError):
                print("Cannot sample release build RSS", file=sys.stderr)
                return 1
            peak = max(peak, rss)
            if rss >= LIMIT:
                print("Release build reached the 4 GB limit", file=sys.stderr)
                return 1
            time.sleep(0.1)
        return build.returncode if build.returncode >= 0 else 128 - build.returncode
    finally:
        # The leader can exit while ps runs, leaving workers in the group.
        with suppress(ProcessLookupError):
            os.killpg(build.pid, signal.SIGKILL)
        print(f"Sampled peak group RSS: {peak} bytes", flush=True)


def main(command):
    if not command or not command[0]:
        print("usage: measure_release_build.py COMMAND [ARG ...]", file=sys.stderr)
        return 64
    try:
        build = subprocess.Popen(command, start_new_session=True)
    except OSError:
        print(f"Cannot start release command: {command[0]}", file=sys.stderr)
        return 1
    with build:
        return monitor(build)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
