// node --test spec/wasm32/crystal_wasi_fs_spec.mjs
import assert from "node:assert/strict";
import { test } from "node:test";
import { ERRNO, MemoryFileSystem, WasiHost } from "../../samples/wasm/frontend/crystal_wasi.mjs";

const encoder = new TextEncoder();
const decoder = new TextDecoder();

function makeWasiSyscallHarness() {
  const fs = new MemoryFileSystem();
  const host = new WasiHost({
    args: ["test"],
    env: {},
    fs,
    stdout: () => {},
    stderr: () => {},
  });
  host.memory = new WebAssembly.Memory({ initial: 2 });
  const syscalls = host.imports.wasi_snapshot_preview1;
  let scratch = 256;

  function writePath(text) {
    const bytes = encoder.encode(text);
    const ptr = scratch;
    host.bytes().set(bytes, ptr);
    scratch += bytes.length + 8;
    return [ptr, bytes.length];
  }

  function openDir(path) {
    const [ptr, len] = writePath(path);
    const fdOut = scratch;
    scratch += 8;
    const err = syscalls.path_open(3, 0, ptr, len, 2 /* OFLAGS.DIRECTORY */, 0n, 0n, 0, fdOut);
    assert.equal(err, ERRNO.SUCCESS);
    return host.view().getUint32(fdOut, true);
  }

  function openFile(path) {
    const [ptr, len] = writePath(path);
    const fdOut = scratch;
    scratch += 8;
    const err = syscalls.path_open(3, 0, ptr, len, 0, 0n, 0n, 0, fdOut);
    assert.equal(err, ERRNO.SUCCESS);
    return host.view().getUint32(fdOut, true);
  }

  function renamePath(oldPath, newPath) {
    const [oldPtr, oldLen] = writePath(oldPath);
    const [newPtr, newLen] = writePath(newPath);
    return syscalls.path_rename(3, oldPtr, oldLen, 3, newPtr, newLen);
  }

  function readDirNames(dirFd) {
    const bufPtr = 8192;
    const bufLen = 4096;
    const usedPtr = 8184;
    const err = syscalls.fd_readdir(dirFd, bufPtr, bufLen, 0n, usedPtr);
    assert.equal(err, ERRNO.SUCCESS);
    const used = host.view().getUint32(usedPtr, true);
    const names = [];
    let offset = 0;
    while (offset + 24 <= used) {
      const nameLen = host.view().getUint32(bufPtr + offset + 16, true);
      const nameBytes = host.bytes().subarray(bufPtr + offset + 24, bufPtr + offset + 24 + nameLen);
      names.push(decoder.decode(nameBytes));
      offset += 24 + nameLen;
    }
    return names;
  }

  return { fs, host, openDir, openFile, renamePath, readDirNames };
}

test("path_rename moves an entire directory subtree atomically, updates open descriptors, and advances both parent timestamps", () => {
  const { fs, host, openDir, openFile, renamePath, readDirNames } = makeWasiSyscallHarness();

  fs.mkdirs("/app/src");
  fs.mkdirs("/app/dest");
  fs.writeFile("/app/src/views/layout.ecr", encoder.encode("<main><%= content %></main>"));
  fs.writeFile("/app/src/views/home/index.ecr", encoder.encode("<h1>Hello</h1>"));
  fs.writeFile("/app/src/views/shared/_nav.ecr", encoder.encode("<nav>Links</nav>"));

  const viewsDirFd = openDir("/app/src/views");
  const nestedDirFd = openDir("/app/src/views/home");
  const openTemplateFd = openFile("/app/src/views/home/index.ecr");

  const oldParentMtimeBefore = fs.nodes.get("/app/src").mtimeNs;
  const newParentMtimeBefore = fs.nodes.get("/app/dest").mtimeNs;
  const dirMtimeBefore = fs.nodes.get("/app/src/views").mtimeNs;

  assert.equal(renamePath("/app/src/views", "/app/dest/templates"), ERRNO.SUCCESS);

  // Every descendant moved to the new prefix; no orphaned keys remain under `/app/src/views`.
  assert.equal(fs.readFileText("/app/dest/templates/layout.ecr"), "<main><%= content %></main>");
  assert.equal(fs.readFileText("/app/dest/templates/home/index.ecr"), "<h1>Hello</h1>");
  assert.equal(fs.readFileText("/app/dest/templates/shared/_nav.ecr"), "<nav>Links</nav>");
  assert.deepEqual(fs.children("/app/dest/templates"), ["home", "layout.ecr", "shared"]);
  assert.deepEqual(fs.children("/app/dest/templates/home"), ["index.ecr"]);

  for (const key of fs.nodes.keys()) {
    assert.ok(!key.startsWith("/app/src/views"), `orphaned key remained after rename: ${key}`);
  }
  assert.deepEqual(fs.children("/app/src"), []);

  // Directory node and both parent directories advanced their monotonic mtimeNs timestamps.
  assert.ok(fs.nodes.get("/app/dest/templates").mtimeNs > dirMtimeBefore);
  assert.ok(fs.nodes.get("/app/src").mtimeNs > oldParentMtimeBefore);
  assert.ok(fs.nodes.get("/app/dest").mtimeNs > newParentMtimeBefore);

  // Open directory and file descriptors now point at the moved paths and enumerate moved children.
  assert.equal(host.fds.get(viewsDirFd).path, "/app/dest/templates");
  assert.equal(host.fds.get(nestedDirFd).path, "/app/dest/templates/home");
  assert.equal(host.fds.get(openTemplateFd).path, "/app/dest/templates/home/index.ecr");
  assert.deepEqual(readDirNames(viewsDirFd), [".", "..", "home", "layout.ecr", "shared"]);
  assert.deepEqual(readDirNames(nestedDirFd), [".", "..", "index.ecr"]);
});

test("path_rename rejects self-descendant and root moves without mutating the filesystem", () => {
  const { fs, renamePath } = makeWasiSyscallHarness();
  fs.writeFile("/app/views/home/index.ecr", encoder.encode("ok"));

  const snapshotKeysBefore = [...fs.nodes.keys()].sort();
  const parentMtimeBefore = fs.nodes.get("/app").mtimeNs;

  assert.equal(renamePath("/app/views", "/app/views/sub"), ERRNO.INVAL);
  assert.equal(renamePath("/app/views", "/app/views/home/nested"), ERRNO.INVAL);
  assert.equal(renamePath("/", "/copy"), ERRNO.INVAL);
  assert.equal(renamePath("/app/views", "/"), ERRNO.INVAL);

  assert.deepEqual([...fs.nodes.keys()].sort(), snapshotKeysBefore);
  assert.equal(fs.readFileText("/app/views/home/index.ecr"), "ok");
  assert.equal(fs.nodes.get("/app").mtimeNs, parentMtimeBefore);
});

test("path_rename enforces destination type and emptiness constraints before mutating and permits valid replacements", () => {
  const { fs, renamePath } = makeWasiSyscallHarness();

  fs.writeFile("/app/dir_src/child.ecr", encoder.encode("child"));
  fs.writeFile("/app/file_src.cr", encoder.encode("new_file_body"));
  fs.writeFile("/app/existing_file.cr", encoder.encode("old_file_body"));
  fs.writeFile("/app/nonempty_dir/keep.cr", encoder.encode("keep"));
  fs.mkdirs("/app/empty_dir");

  // Incompatible collisions fail atomically without touching source or target.
  assert.equal(renamePath("/app/dir_src", "/app/existing_file.cr"), ERRNO.NOTDIR);
  assert.equal(renamePath("/app/file_src.cr", "/app/nonempty_dir"), ERRNO.ISDIR);
  assert.equal(renamePath("/app/dir_src", "/app/nonempty_dir"), ERRNO.NOTEMPTY);
  assert.equal(renamePath("/app/missing", "/app/target"), ERRNO.NOENT);
  assert.equal(renamePath("/app/file_src.cr", "/app/no_such_parent/out.cr"), ERRNO.NOENT);
  assert.equal(renamePath("/app/file_src.cr", "/app/existing_file.cr/under_file.cr"), ERRNO.NOTDIR);

  assert.equal(fs.readFileText("/app/dir_src/child.ecr"), "child");
  assert.equal(fs.readFileText("/app/existing_file.cr"), "old_file_body");
  assert.equal(fs.readFileText("/app/nonempty_dir/keep.cr"), "keep");

  // Replacing an existing file with a file succeeds and advances parent mtimeNs.
  const parentBeforeFileReplace = fs.nodes.get("/app").mtimeNs;
  assert.equal(renamePath("/app/file_src.cr", "/app/existing_file.cr"), ERRNO.SUCCESS);
  assert.equal(fs.readFileBytes("/app/file_src.cr"), null);
  assert.equal(fs.readFileText("/app/existing_file.cr"), "new_file_body");
  assert.ok(fs.nodes.get("/app").mtimeNs > parentBeforeFileReplace);

  // Replacing an existing empty directory with a directory subtree succeeds.
  const parentBeforeDirReplace = fs.nodes.get("/app").mtimeNs;
  assert.equal(renamePath("/app/dir_src", "/app/empty_dir"), ERRNO.SUCCESS);
  assert.equal(fs.nodes.has("/app/dir_src"), false);
  assert.equal(fs.readFileText("/app/empty_dir/child.ecr"), "child");
  assert.ok(fs.nodes.get("/app").mtimeNs > parentBeforeDirReplace);
});
