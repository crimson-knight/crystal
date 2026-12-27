"""Checks the byte decision without allocating a 4 GB process."""
import io
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from contextlib import redirect_stderr, redirect_stdout
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import measure_release_build as measure


class ReleaseBuild(unittest.TestCase):
    def test_command_line(self):
        for args, code, message in [
            ([], 64, "usage: measure_release_build.py COMMAND [ARG ...]"),
            ([""], 64, "usage: measure_release_build.py COMMAND [ARG ...]"),
            (["./absent-command"], 1, "Cannot start release command: ./absent-command"),
        ]:
            result = subprocess.run([sys.executable, measure.__file__, *args],
                                    capture_output=True, text=True)
            self.assertEqual((result.returncode, result.stdout, result.stderr),
                             (code, "", message + "\n"))

    def test_process_rows(self):
        for rows, expected in [
            ("", 0), (" 7 0", 0), ("7 1", 1024),
            ("\n7\n7 ?\n7 -1\n7 2 3\nother 6\n8 19\n7 2\n  7 1", 3072),
            ("7 3906249", 3_999_998_976), ("7 3906250", 4_000_000_000),
            ("7 3906251", 4_000_001_024),
        ]:
            self.assertEqual(measure.group_bytes(rows, 7), expected)

    def test_the_whole_build_stays_below_four_billion_bytes(self):
        limit = "Release build reached the 4 GB limit\n"
        for readings, code, error in [
            ([0, 1, 0], 0, ""), ([3_999_999_999, 2], 0, ""),
            ([0, 4_000_000_000], 1, limit), ([4_000_000_001], 1, limit),
            ([OSError()], 1, "Cannot sample release build RSS\n"),
        ]:
            with self.subTest(readings=readings):
                build = Mock(pid=7, returncode=0)
                build.poll.side_effect = [None] * len(readings) + [0]
                out, err = io.StringIO(), io.StringIO()
                with patch.object(measure, "sample", side_effect=readings), \
                        patch.object(os, "killpg", side_effect=ProcessLookupError) as kill, \
                        redirect_stdout(out), redirect_stderr(err):
                    self.assertEqual(measure.monitor(build), code)
                kill.assert_called_once_with(7, signal.SIGKILL)
                peak = max((x for x in readings if isinstance(x, int)), default=0)
                self.assertEqual(out.getvalue(), f"Sampled peak group RSS: {peak} bytes\n")
                self.assertEqual(err.getvalue(), error)

    def test_real_child_status(self):
        for command, status in [("exit 0", 0), ("exit 1", 1), ("exit 37", 37),
                                ("exit 255", 255), ("kill -TERM $$", 143)]:
            result = subprocess.run([sys.executable, measure.__file__, "sh", "-c", command],
                                    capture_output=True, text=True, timeout=10)
            self.assertEqual((result.returncode, result.stderr), (status, ""))
            self.assertRegex(result.stdout, r"^Sampled peak group RSS: [0-9]+ bytes\n$")

    def test_limit_stops_the_leader_and_worker(self):
        with tempfile.TemporaryDirectory() as folder:
            worker = Path(folder) / "worker"
            leader = []

            def sample(pid):
                leader.append(pid)
                for _ in range(200):
                    if worker.exists() and worker.read_text().strip():
                        return 4_000_000_000
                    time.sleep(0.01)
                self.fail("worker never started")

            command = ["sh", "-c", 'sleep 10 & echo $! > "$1"; wait', "sh", str(worker)]
            out, err = io.StringIO(), io.StringIO()
            with patch.object(measure, "sample", sample), redirect_stdout(out), redirect_stderr(err):
                self.assertEqual(measure.main(command), 1)
            self.assertEqual(err.getvalue(), "Release build reached the 4 GB limit\n")
            self.assertEqual(out.getvalue(), "Sampled peak group RSS: 4000000000 bytes\n")
            for pid in (leader[0], int(worker.read_text())):
                for _ in range(100):
                    state = subprocess.run(["ps", "-p", str(pid), "-o", "stat="],
                                           capture_output=True, text=True).stdout.strip()
                    if not state or state.startswith("Z"):
                        break
                    time.sleep(0.01)
                else:
                    self.fail(f"process {pid} survived the limit")


if __name__ == "__main__":
    unittest.main()
