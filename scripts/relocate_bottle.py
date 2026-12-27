import pathlib
import re
import sys

for arg in sys.argv[1:]:
    path = pathlib.Path(arg)
    data = path.read_bytes()
    if data[:4] != b"\x7fELF":
        sys.exit("Expected ELF: " + arg)
    loader = b"/lib/ld-linux-aarch64.so.1" if data[18] == 183 else b"/lib64/ld-linux-x86-64.so.2"
    def relocate(match):
        old = match.group()
        if old == b"@@HOMEBREW_PREFIX@@/lib/ld.so":
            new = loader
        elif path.name == "minecart":
            new = b""
        elif path.name == "agent-crystal-bin":
            new = b"$ORIGIN/../lib"
        else:
            new = b"$ORIGIN"
        if len(new) > len(old):
            sys.exit("Insufficient relocation space")
        return new.ljust(len(old), b"\0")
    data = re.sub(rb"(?:\$ORIGIN/../lib:)?@@HOMEBREW_PREFIX@@/[^\0]*", relocate, data)
    path.write_bytes(data)
