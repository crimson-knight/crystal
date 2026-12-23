"""Writes the ordinary programs the base comparison builds: every sample, and
every program the compiler's own specs hold in a heredoc, except those that
mention Bounds. Usage: extract_programs.py BASE_TREE OUTPUT_DIRECTORY"""
import glob
import os
import re
import sys

base, out = sys.argv[1], sys.argv[2]
os.makedirs(out + "/samples", exist_ok=True)
os.makedirs(out + "/fixtures", exist_ok=True)
rows = []
for path in sorted(glob.glob(base + "/samples/*.cr")):
    name = os.path.basename(path)
    open(f"{out}/samples/{name}", "w").write(open(path).read())
    rows.append(f"samples/{name}\tsamples/{name}")
count = skipped = 0
for folder in ("semantic", "codegen", "normalize", "macro"):
    for path in sorted(glob.glob(f"{base}/spec/compiler/{folder}/**/*_spec.cr", recursive=True)):
        text = open(path).read()
        for m in re.finditer(r"<<-('?)([A-Z]+)\1([^\n]*)\n(.*?)\n([ \t]*)\2\b", text, re.S):
            raw, body, indent = m.group(1), m.group(4), m.group(5)
            if m.group(2) not in ("CRYSTAL", "CR", "CODE"):
                continue
            if not raw:
                if re.search(r"(?<!\\)#\{", body):
                    skipped += 1  # the spec fills in values of its own
                    continue
                body = body.replace("\\#{", "#{").replace("\\{", "{").replace("\\\\", "\\")
            if "Bounds" in body:
                skipped += 1
                continue
            body = "\n".join(l[len(indent):] if l.startswith(indent) else l for l in body.split("\n")) + "\n"
            name = f"fixtures/f{count:05d}.cr"
            open(f"{out}/{name}", "w").write(body)
            rows.append(f"{name}\t{os.path.relpath(path, base)}:{text.count(chr(10), 0, m.start()) + 1}")
            count += 1
open(out + "/index.tsv", "w").write("\n".join(rows) + "\n")
print(len(rows), "programs:", len(rows) - count, "samples,", count, "from specs;", skipped, "skipped")
