"""Samples the build process group, including the linker and codegen workers."""
import os
import signal
import subprocess
import sys
import time

limit = 4_000_000_000
peak = 0
with subprocess.Popen(sys.argv[1:], start_new_session=True) as build:
    try:
        while build.poll() is None:
            rows = subprocess.check_output(["ps", "-axo", "pgid=,rss="], text=True)
            rss = sum(int(size) * 1024 for group, size in map(str.split, rows.splitlines())
                      if int(group) == build.pid)
            peak = max(peak, rss)
            if rss >= limit:
                sys.exit("Release build reached the 4 GB limit")
            time.sleep(0.1)
        sys.exit(build.returncode)
    finally:
        if build.poll() is None:
            os.killpg(build.pid, signal.SIGKILL)
        print(f"Sampled peak group RSS: {peak} bytes", flush=True)
