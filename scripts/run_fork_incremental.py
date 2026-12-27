"""Run the incremental binary in whole-file groups on the same CI runner."""
import os
import shlex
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
    # On Linux run 52022369858 they accounted for 451, 680 and 663 seconds.
    # New files join their family, with no stored counts or line numbers.
    if file in ("spec/compiler-cli/crystal-build-infer-persist_spec.cr",
                "spec/compiler-cli/crystal-build-infer-reuse_spec.cr"):
        return "inference"
    if (file.startswith(("spec/compiler-cli/", "spec/compiler/incremental/"))
            or file == "spec/compiler/incremental_rebuild_spec.cr"):
        return "cli"
    return "compiler"


def read_report(path, files):
    """Keep all names at a shared source line, including their multiplicity."""
    try:
        if path.is_symlink() or not path.is_file():
            raise ValueError("expected a regular file")
        suite = ET.parse(path).getroot()
        if suite.tag != "testsuite" or not len(suite) or int(suite.attrib["tests"]) != len(suite):
            raise ValueError("empty or incomplete suite")
        if any(int(suite.attrib[key]) for key in ("errors", "failures", "skipped")):
            raise ValueError("failed or pending examples")
        rows = []
        for case in suite:
            if case.tag != "testcase" or len(case):
                raise ValueError("unexpected result")
            file = files[case.attrib["file"]]
            line = int(case.attrib["line"])
            name = case.attrib["name"]
            if line < 1 or not name:
                raise ValueError("missing example location or name")
            rows.append((file, line, name))
        return rows, suite
    except (ET.ParseError, OSError, ValueError, KeyError) as error:
        raise ValueError(f"invalid report {path}: {error}") from error


def command(args, image, **directories):
    """Python stays on the runner. Linux runs the binary inside the build image."""
    if image is None:
        return args, dict(os.environ, **{name: str(path) for name, path in directories.items()})

    def mounted(path):
        return str(Path("/mnt") / path.relative_to(Path.cwd()))

    settings = [f"{name}={mounted(path)}" for name, path in directories.items()]
    words = [mounted(arg) if isinstance(arg, Path) else arg for arg in args]
    # in-image takes one POSIX shell command and starts with a clean environment.
    inside = ["env", "CRYSTAL_WORKERS=" + os.environ["CRYSTAL_WORKERS"], *settings, *words]
    return [image, shlex.join(inside) + " < /dev/null"], None


def run_workers(folder, parts, files, listing, image=None):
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
            dirs = {"TMPDIR": folder / str(index), "CRYSTAL_CACHE_DIR": folder / (key + "-cache")}
            if image is not None:
                dirs["HOME"] = folder / (key + "-home")
            args, env = command(args, image, **dirs)
            with log.open("xb") as stream:
                process = children.enter_context(subprocess.Popen(
                    args, env=env, stdin=subprocess.DEVNULL, stdout=stream, stderr=subprocess.STDOUT))
            jobs.append((key, process, output, log))

        failed = []
        for key, process, output, log in jobs:
            status = process.wait()
            if status or not listing:
                platform = "Linux" if image is not None else "Mac"
                print(f"{platform} incremental {key} {option}", flush=True)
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


def run(paths, folder, image):
    files = {}
    resolved = set()
    for path in paths:
        absolute = Path(path).resolve(strict=True)
        if absolute in resolved:
            raise ValueError(f"duplicate spec file: {path}")
        resolved.add(absolute)
        reported = Path("/mnt") / path if image is not None else absolute
        files[str(reported)] = files[path] = path
    skips = set(os.environ.get("SPEC_FILES_SKIPPED_HERE", "").split())
    full = folder / "listed.xml"
    args, env = command([BINARY, "--dry-run", "--order=default", "--junit_output", full], image)
    subprocess.run(args, env=env, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, check=True)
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
        if image is not None:
            (folder / (key + "-home")).mkdir(mode=0o700)

    # Prove the locations select the full assigned lists before running.
    if len(parts) > 1:
        run_workers(folder, parts, files, True, image)
    reports = run_workers(folder, parts, files, False, image)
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
        # Linux mounts the checkout at /mnt. The host's RUNNER_TEMP holds
        # the wrapper but is outside the mount. Keep both socket paths short.
        linux = os.environ.get("RUNNER_OS") == "Linux"
        image = Path(os.environ["RUNNER_TEMP"]) / "in-image" if linux else None
        parent = ".ci" if linux else os.environ.get("RUNNER_TEMP") or None
        with tempfile.TemporaryDirectory(prefix="i", dir=parent) as directory:
            run(sys.argv[1:], Path(directory).resolve(), image)
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit(f"::error::{error}")
