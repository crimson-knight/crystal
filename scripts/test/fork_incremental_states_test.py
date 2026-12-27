"""Compare each worker's saved dry run to the exact freshly produced inventory."""
import io
import itertools
import os
from pathlib import Path
import shlex
import sys
from tempfile import TemporaryDirectory
from unittest.mock import patch
from xml.etree import ElementTree as ET

SCRIPTS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(SCRIPTS))
import run_fork_incremental as runner

FILES = ("spec/compiler/example_spec.cr", "spec/compiler/other_spec.cr")
SENTINEL = ("spec/compiler-cli/sibling_spec.cr", 9, "unchanged sibling")


def inventory(keys):
    # Cases 0 and 1 share one location, as macro-generated specs do.
    return [(FILES[(key >> 3) & 1], 1 + ((key & 3) // 2), "case-%d" % (key & 7))
            for key in keys]


def report(path, rows):
    suite = ET.Element("testsuite", tests=str(len(rows)), errors="0", failures="0", skipped="0")
    suite.text = "\n"
    for file, line, name in rows:
        ET.SubElement(suite, "testcase", file=file, line=str(line), name=name).tail = "\n"
    ET.ElementTree(suite).write(path, encoding="utf-8")


def changes(items):
    missing = sorted(set(range(4)) - {i & 3 for i in items})
    for i in range(len(items) + 1):
        for new in missing:
            yield "add", items[:i] + (new,) + items[i:]
    for i, key in enumerate(items):
        rest = items[:i] + items[i+1:]
        yield "remove", rest
        for new in missing:
            yield "replace", items[:i] + (new,) + items[i+1:]
        yield "rename", items[:i] + (key ^ 4,) + items[i+1:]
        yield "move", items[:i] + (key ^ 8,) + items[i+1:]
    for order in itertools.permutations(items):
        if order != items:
            yield "reorder", order


def graph():
    starts = [s for n in range(5) for s in itertools.permutations(range(4), n)]
    edges, sequences = set(), set()
    edits = pairs = 0
    for before in starts:
        edges.add((before, before))
        for op, during in changes(before):
            edits += 1
            edges.update([(before, during), (during, during)])
            for second, after in changes(during):
                pairs += 1
                sequences.add((op, second))
                # Both old inventories, fresh computation and restoration.
                edges.update([(before, after), (during, after), (after, after), (after, before)])
    if len(starts) != 65 or len(sequences) != 36:
        raise AssertionError("incomplete transitions")
    print("SPACE", len(starts), edits, pairs, len(sequences), len(edges))
    return sorted(edges)


class MemoryReport(io.BytesIO):
    """The worker writes JUnit and read_report parses those bytes."""

    def __init__(self, name):
        super().__init__()
        self.name = name

    def exists(self):
        return self.tell() != 0

    def is_symlink(self):
        return False

    def is_file(self):
        return bool(self.getvalue())

    def with_suffix(self, suffix):
        return self

    def open(self, mode):
        return io.BytesIO()


class WorkDirectory:
    def __truediv__(self, name):
        return MemoryReport(name)


def compare(edges):
    files = {file: file for file in (*FILES, SENTINEL[0])}
    folder = WorkDirectory()

    class Worker:
        def __init__(self, argv, **options):
            path = argv[argv.index("--junit_output") + 1]
            rows = [SENTINEL] if path.name.startswith("cli--") else fresh
            report(path, rows)
            path.seek(0)

        def __enter__(self):
            return self

        def __exit__(self, *args):
            return False

        def wait(self):
            return 0

    counts = [0, 0]
    with open(os.devnull, "w") as stream, patch.object(sys, "stdout", stream), \
            patch.object(runner.subprocess, "Popen", Worker):
        for previous, current in edges:
            saved, fresh = inventory(previous), inventory(current)
            parts = {"compiler": saved, "cli": [SENTINEL]}
            for listing in (True, False):
                try:
                    received = runner.run_workers(folder, parts, files, listing)
                except ValueError as error:
                    reason = runner.INVENTORY_RULE if fresh else "empty or incomplete suite"
                    if reason not in str(error):
                        raise
                    accepted = False
                else:
                    accepted = True
                    actual = [(r.get("file"), int(r.get("line")), r.get("name"))
                              for r in received["compiler"]]
                    if actual != fresh or len(received["cli"]) != 1:
                        raise AssertionError(f"{runner.INVENTORY_RULE} Wrong worker or example.")
                if accepted != (bool(fresh) and fresh == saved):
                    raise AssertionError(f"{runner.INVENTORY_RULE} Listing={listing}, "
                                         f"{previous} -> {current}, accepted={accepted}")
                counts[int(accepted)] += 1
    # Reuse of an existing path must stop before launching a worker.
    with TemporaryDirectory() as temp:
        root = Path(temp)
        report(root / "compiler--verbose.xml", inventory((0,)))
        with patch.object(runner.subprocess, "Popen", side_effect=AssertionError("started with a stale path")):
            try:
                runner.run_workers(root, {"compiler": inventory((0,))}, files, False)
                raise AssertionError("the worker must refuse stale output")
            except ValueError as error:
                if "stale result" not in str(error):
                    raise
    print("PASS result and listing", sum(counts), "refused", counts[0], "accepted", counts[1])


def check_image():
    wrapper = Path("/host runner/in-image")
    output = Path.cwd() / ".ci/jobs/worker report.xml"
    location = "spec/compiler/name with ' and $x.cr:12"
    words = [runner.BINARY, "--junit_output", output, "--location", location]
    with patch.dict(os.environ, CRYSTAL_WORKERS="2"):
        cmd, env = runner.command(words, wrapper, TMPDIR=output.parent)
    expected = ["env", "CRYSTAL_WORKERS=2", "TMPDIR=/mnt/.ci/jobs", runner.BINARY,
                "--junit_output", "/mnt/.ci/jobs/worker report.xml", "--location", location, "<", "/dev/null"]
    rule = "The image must receive complete arguments and only mounted paths."
    try:
        parsed = shlex.split(cmd[1])
    except ValueError as error:
        raise AssertionError(rule) from error
    if env is not None or cmd[0] != wrapper or parsed != expected:
        raise AssertionError(rule)

    # A later launch failure must close the already started worker before
    # the temporary directory can disappear.
    with TemporaryDirectory(dir=".") as temp, patch.dict(os.environ, CRYSTAL_WORKERS="2"):
        with patch.object(runner.subprocess, "Popen") as launch:
            first = launch.return_value
            launch.side_effect = [first, OSError("second launch failed")]
            try:
                runner.run_workers(Path(temp).resolve(), {"cli": [SENTINEL], "compiler": inventory((0,))},
                                   {}, True, wrapper)
                raise AssertionError("An unsuccessful launch must fail the group.")
            except OSError as error:
                if str(error) != "second launch failed":
                    raise
            if launch.call_count != 2 or first.__exit__.call_count != 1:
                raise AssertionError("A later launch failure must reap the earlier worker.")
    print("PASS image arguments and interrupted worker launch")


if __name__ == "__main__":
    compare(graph())
    check_image()
