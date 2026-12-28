"""Run one Mac incremental binary in parallel, keeping each file together."""
import os
from contextlib import ExitStack
from itertools import zip_longest
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET


BINARY = ".build/fork_spec"
CHECK = "scripts/check_spec_group_files_ran.sh"
INVENTORY_RULE = "Each worker must return exactly its listed examples in order."


def group(file):
    # On #589 these three sets accounted for 898, 933 and 865 seconds.
    # New files join their family, with no stored counts or line numbers.
    if file in ("spec/compiler-cli/crystal-build-infer-persist_spec.cr",
                "spec/compiler-cli/crystal-build-infer-reuse_spec.cr"):
        return "inference"
    if (file.startswith(("spec/compiler-cli/", "spec/compiler/incremental/"))
            or file == "spec/compiler/incremental_rebuild_spec.cr"):
        return "cli"
    return "compiler"


def check_totals(suite, count):
    if not count or int(suite.attrib["tests"]) != count:
        raise ValueError("empty or incomplete suite")
    if any(int(suite.attrib[key]) for key in ("errors", "failures", "skipped")):
        raise ValueError("failed or pending examples")


def read_report(path, files):
    """Keep all names at a shared source line, including their multiplicity."""
    try:
        if path.is_symlink() or not path.is_file():
            raise ValueError("expected a regular file")
        root = ET.parse(path).getroot()
        suites = list(root) if root.tag == "testsuites" else [root]
        cases = []
        for suite in suites:
            if suite.tag != "testsuite" or any(node.tag not in ("properties", "testcase") for node in suite):
                raise ValueError("unexpected result")
            group_cases = suite.findall("testcase")
            check_totals(suite, len(group_cases))
            cases.extend(group_cases)
        if root.tag == "testsuites":
            check_totals(root, len(cases))
        rows = []
        for case in cases:
            if any(child.tag not in ("properties", "system-out", "system-err") for child in case):
                raise ValueError("unexpected result")
            file = files[case.attrib["file"]]
            line = int(case.attrib["line"])
            name = case.attrib["name"]
            if line < 1 or not name:
                raise ValueError("missing example location or name")
            rows.append((file, line, name))
        return rows, cases
    except (ET.ParseError, OSError, ValueError, KeyError) as error:
        raise ValueError(f"invalid report {path}: {error}") from error


def run_workers(folder, parts, files, listing):
    # All output paths are fresh, even when a previous run was interrupted.
    jobs = []
    option = "--dry-run" if listing else "--verbose"
    reports = {}
    for key in parts:
        output = folder / (key + option + ".xml")
        if output.exists() or output.is_symlink():
            raise ValueError(f"invalid report {output}: stale result")
    # A launch error in a later worker must still reap the earlier ones.
    with ExitStack() as children:
        for index, (key, rows) in enumerate(parts.items()):
            output = folder / (key + option + ".xml")
            log = output.with_suffix(".log")
            # Repeated --location selects every example on that line. Never
            # split a file, even when macros emit several examples on one line.
            args = [BINARY, option, "--order=default", "--junit_output", output]
            if len(parts) > 1:
                for file, line in dict.fromkeys((f, n) for f, n, _ in rows):
                    args.extend(["--location", f"{file}:{line}"])
            env = dict(os.environ, TMPDIR=str(folder / str(index)),
                       CRYSTAL_CACHE_DIR=str(folder / (key + "-cache")))
            with log.open("xb") as stream:
                process = children.enter_context(subprocess.Popen(
                    args, env=env, stdin=subprocess.DEVNULL, stdout=stream, stderr=subprocess.STDOUT))
            jobs.append((key, process, output, log))

        failed = []
        for key, process, output, log in jobs:
            status = process.wait()
            if status or not listing:
                print(f"Mac incremental {key} {option}", flush=True)
                with log.open("rb") as stream:
                    shutil.copyfileobj(stream, sys.stdout.buffer)
                sys.stdout.buffer.flush()
            if status:
                failed.append(f"{key} (exit {status})")
        if failed:
            raise ValueError("worker failed: " + ", ".join(failed))

        for key, _, output, _ in jobs:
            rows, suite = read_report(output, files)
            for expected, actual in zip_longest(parts[key], rows):
                if actual != expected:
                    raise ValueError(f"example mismatch in {key} {option}: {INVENTORY_RULE} "
                                     f"Expected {expected!r}, got {actual!r}")
            reports[key] = suite
    return reports


def run(paths, folder):
    files = {}
    for path in paths:
        absolute = str(Path(path).resolve(strict=True))
        if absolute in files or path in files:
            raise ValueError(f"duplicate spec file: {path}")
        files[absolute] = files[path] = path
    skips = set(os.environ.get("SPEC_FILES_SKIPPED_HERE", "").split())
    full = folder / "listed.xml"
    subprocess.run([BINARY, "--dry-run", "--order=default", "--junit_output", full],
                   stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, check=True)
    inventory, _ = read_report(full, files)
    listed = {file for file, _, _ in inventory}
    if skips - set(paths) or skips & listed:
        raise ValueError("invalid platform skip")
    missing = set(paths) - listed - skips
    if missing:
        raise ValueError("missing examples: " + ", ".join(sorted(missing)))

    parts = {}
    for row in inventory:
        parts.setdefault(group(row[0]), []).append(row)
    for index, key in enumerate(parts):
        (folder / str(index)).mkdir(mode=0o700)
        (folder / (key + "-cache")).mkdir(mode=0o700)

    # Prove the locations select the full assigned lists before running.
    if len(parts) > 1:
        run_workers(folder, parts, files, True)
    reports = run_workers(folder, parts, files, False)
    combined = ET.Element("testsuite", tests=str(len(inventory)), skipped="0", errors="0", failures="0")
    combined.text = "\n"
    for suite in reports.values():
        for case in suite:
            case.tail = "\n"
            combined.append(case)
    report = folder / "executed.xml"
    ET.ElementTree(combined).write(report, encoding="utf-8")
    subprocess.run([CHECK, full, report, *paths], check=True)


if __name__ == "__main__":
    try:
        # The short runner temp path leaves room for the build server's
        # Unix socket name. Clean up after all children, on either result.
        with tempfile.TemporaryDirectory(prefix="i", dir=os.environ.get("RUNNER_TEMP") or None) as directory:
            run(sys.argv[1:], Path(directory).resolve())
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit(f"::error::{error}")
