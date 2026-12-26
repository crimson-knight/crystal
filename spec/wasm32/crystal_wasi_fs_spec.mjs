// node --test spec/wasm32/crystal_wasi_fs_spec.mjs
import assert from "node:assert/strict";
import { test } from "node:test";
import { MemoryFileSystem, WasiHost } from "../../samples/wasm/frontend/crystal_wasi.mjs";

// Check numeric WASI results independently of the host implementation.
const ERRNO = { SUCCESS: 0, BADF: 8, EXIST: 20, INVAL: 28, ISDIR: 31, MFILE: 33, NOENT: 44, NOTDIR: 54, NOTEMPTY: 55 };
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

  return { fs, host, openDir, openFile, renamePath, readDirNames, writePath };
}

test("only VFS mutations change stamped bytes, including equal-length writes", () => {
  const { fs, host } = makeWasiSyscallHarness();
  assert.ok(host.env.includes("CRYSTAL_WASI_VFS_GENERATIONS=1"));
  assert.equal(fs.readFileBytes("/missing"), null);
  assert.equal(fs.readFileText("/missing"), null);
  assert.equal(fs.readFileText("/"), null);
  fs.writeFile("/empty", new Uint8Array());
  assert.equal(fs.readFileText("/empty"), "");
  const input = encoder.encode("one");
  const node = fs.writeFile("/main.cr", input);
  const original = node.mtimeNs;
  input.fill(0);
  fs.readFileBytes("/main.cr").fill(0);
  assert.equal(node.mtimeNs, original);
  assert.equal(fs.readFileText("/main.cr"), "one");
  fs.writeFile("/main.cr", encoder.encode("two"));
  assert.ok(node.mtimeNs > original);
  assert.equal(fs.readFileText("/main.cr"), "two");
});

test("the root generation advances on every namespace change, including nested moves", () => {
  const { fs, host } = makeWasiSyscallHarness();
  assert.ok(host.env.includes("CRYSTAL_WASI_TREE_GENERATIONS=1"));
  const root = fs.nodes.get("/");
  const generation = () => root.mtimeNs;
  let previous = generation();
  const changed = () => {
    assert.ok(generation() > previous);
    previous = generation();
  };
  fs.mkdirs("/a/b");
  changed();
  const parent = fs.nodes.get("/a/b");
  fs.writeFile("/a/b/c.cr", encoder.encode("1"));
  changed();
  const firstFile = fs.nodes.get("/a/b/c.cr");
  fs.writeFile("/a/b/c.cr", encoder.encode("2"));
  assert.equal(generation(), previous);
  assert.equal(fs.renameNode("/a/b/c.cr", "/a/./b/c.cr"), ERRNO.SUCCESS);
  assert.equal(generation(), previous);
  assert.equal(fs.renameNode("/missing", "/a/b/c.cr"), ERRNO.NOENT);
  assert.equal(generation(), previous);
  assert.equal(fs.renameNode("/a/b/c.cr", "/a/b/d.cr"), ERRNO.SUCCESS);
  changed();
  assert.equal(fs.nodes.get("/a/b/d.cr"), firstFile);
  assert.ok(fs.deleteNode("/a/b/d.cr"));
  changed();
  assert.equal(fs.nodes.get("/a/b"), parent);
  assert.equal(fs.deleteNode("/a/b/d.cr"), false);
  assert.equal(generation(), previous);
});

test("ArrayBuffer writes snapshot the source at every generation", () => {
  const { fs } = makeWasiSyscallHarness();
  const input = encoder.encode("one");
  const node = fs.writeFile("/main.cr", input.buffer);
  const original = node.mtimeNs;
  input.fill(0);
  assert.equal(node.mtimeNs, original);
  assert.equal(fs.readFileText("/main.cr"), "one");
  const next = encoder.encode("two");
  fs.writeFile("/main.cr", next.buffer);
  assert.ok(node.mtimeNs > original);
  next.fill(0);
  assert.equal(fs.readFileText("/main.cr"), "two");
});

test("syscalls preserve signed i32 pointer bits across 2 GiB and at the final 1, 4, 8 and 64 byte slots", () => {
  const { host } = makeWasiSyscallHarness();
  // Reserve virtual address space. Only the pages containing the probes are touched.
  host.memory = new WebAssembly.Memory({ initial: 65536, maximum: 65536 });
  const api = host.imports.wasi_snapshot_preview1;
  const end = host.memory.buffer.byteLength;
  const view = host.view();
  for (const address of [0x7fffffff, 0x80000000, end - 4]) {
    assert.equal(api.args_sizes_get(address | 0, 0), ERRNO.SUCCESS);
    assert.equal(view.getUint32(address, true), 1);
    assert.equal(view.getUint32(0, true), 5);
  }
  assert.throws(() => api.args_sizes_get(-3, 0), RangeError);
  assert.equal(api.clock_time_get(0, 0n, -8), ERRNO.SUCCESS);
  assert.ok(view.getBigUint64(end - 8, true) > 0n);
  assert.throws(() => api.clock_time_get(0, 0n, -7), RangeError);
  assert.equal(api.fd_filestat_get(3, -64), ERRNO.SUCCESS);
  assert.equal(view.getBigUint64(end - 56, true), 1n);
  assert.throws(() => api.fd_filestat_get(3, -63), RangeError);
  assert.equal(api.fd_prestat_dir_name(3, -1, 1), ERRNO.SUCCESS);
  assert.equal(view.getUint8(end - 1), 47);
  assert.equal(api.path_filestat_get(3, 0, -1, 1, -64), ERRNO.SUCCESS);
  assert.throws(() => api.path_filestat_get(3, 0, -1, 2, 0), RangeError);
  assert.equal(api.fd_filestat_get(99, -64), ERRNO.BADF);

  // Exercise every pointer-bearing import while the signed i32 arguments
  // refer to the final page. Offset arithmetic stays in the Number domain.
  assert.equal(api.args_get(-4, -9), ERRNO.SUCCESS);
  assert.equal(view.getUint32(end - 4, true), end - 9);
  assert.equal(host.string(-9, 5), "test\0");
  assert.equal(api.environ_sizes_get(-8, -4), ERRNO.SUCCESS);
  assert.equal(view.getUint32(end - 8, true), 2);
  assert.equal(api.environ_get(-8, -128), ERRNO.SUCCESS);
  assert.equal(view.getUint32(end - 8, true), end - 128);
  assert.equal(api.fd_prestat_get(3, -8), ERRNO.SUCCESS);
  assert.equal(view.getUint32(end - 4, true), 1);
  assert.equal(api.fd_fdstat_get(3, -24), ERRNO.SUCCESS);
  assert.equal(view.getUint8(end - 24), 3);
  assert.throws(() => api.fd_fdstat_get(3, -23), RangeError);
  assert.equal(api.random_get(-1, 1), ERRNO.SUCCESS);
  assert.throws(() => api.random_get(-1, 2), RangeError);
  view.setBigUint64(end - 96, 77n, true);
  view.setUint8(end - 88, 0);
  assert.equal(api.poll_oneoff(-96, -48, 1, -4), ERRNO.SUCCESS);
  assert.equal(view.getBigUint64(end - 48, true), 77n);
  assert.equal(view.getUint32(end - 4, true), 1);

  view.setUint8(end - 10, 97);
  assert.equal(api.path_open(3, 0, -10, 1, 1, 0n, 0n, 0, -4), ERRNO.SUCCESS);
  const fd = view.getUint32(end - 4, true);
  assert.equal(fd, 4);
  view.setUint32(end - 32, end - 10, true);
  view.setUint32(end - 28, 1, true);
  assert.equal(api.fd_write(fd, -32, 1, -4), ERRNO.SUCCESS);
  assert.equal(view.getUint32(end - 4, true), 1);
  assert.equal(host.fs.readFileText("/a"), "a");
  assert.equal(api.fd_seek(fd, -1n, 1, -8), ERRNO.SUCCESS);
  assert.equal(view.getBigUint64(end - 8, true), 0n);
  assert.equal(api.fd_seek(fd, -1n, 1, -8), ERRNO.INVAL);
  view.setUint8(end - 10, 0);
  assert.equal(api.fd_pread(fd, -32, 1, 0n, -4), ERRNO.SUCCESS);
  assert.equal(view.getUint8(end - 10), 97);
  assert.equal(view.getUint32(end - 4, true), 1);
  view.setUint8(end - 10, 0);
  assert.equal(api.fd_read(fd, -32, 1, -4), ERRNO.SUCCESS);
  assert.equal(view.getUint8(end - 10), 97);
  assert.equal(view.getUint32(end - 4, true), 1);
  assert.equal(api.fd_readdir(3, -29, 25, 2n, -4), ERRNO.SUCCESS);
  assert.equal(view.getUint32(end - 4, true), 25);
  assert.equal(host.string(-5, 1), "a");
  assert.equal(api.fd_close(fd), ERRNO.SUCCESS);
});

test("replacement preserves both open directory identities through refusal, replacement and a second move", () => {
  const { fs, host, openDir, readDirNames, renamePath } = makeWasiSyscallHarness();
  const api = host.imports.wasi_snapshot_preview1;
  fs.writeFile("/src/child", encoder.encode("payload"));
  fs.writeFile("/dst/blocker", encoder.encode("held"));
  const src = openDir("/src");
  const dst = openDir("/dst");
  function inode(fd) {
    assert.equal(api.fd_filestat_get(fd, 128), ERRNO.SUCCESS);
    return host.view().getBigUint64(136, true);
  }
  const original = inode(dst);
  const incoming = inode(src);
  assert.notEqual(incoming, original);
  assert.equal(renamePath("/src", "/dst"), ERRNO.NOTEMPTY);
  assert.deepEqual(readDirNames(dst), [".", "..", "blocker"]);
  assert.deepEqual(readDirNames(src), [".", "..", "child"]);
  fs.deleteNode("/dst/blocker");
  assert.deepEqual(readDirNames(dst), [".", ".."]);
  assert.equal(renamePath("/src", "/dst"), ERRNO.SUCCESS);
  assert.equal(inode(openDir("/dst")), incoming);
  assert.equal(inode(src), incoming);
  assert.equal(inode(dst), original);
  assert.deepEqual(readDirNames(src), [".", "..", "child"]);
  assert.deepEqual(readDirNames(dst), [".", ".."]);
  assert.equal(host.view().getBigUint64(8192 + 8, true), original);
  host.bytes().set(encoder.encode("child"), 96);
  assert.equal(api.path_filestat_get(dst, 0, 96, 5, 128), ERRNO.BADF);
  assert.equal(api.path_create_directory(dst, 96, 5), ERRNO.BADF);
  assert.equal(api.path_filestat_get(src, 0, 96, 5, 128), ERRNO.SUCCESS);
  assert.equal(renamePath("/dst", "/moved"), ERRNO.SUCCESS);
  fs.writeFile("/dst/reused", encoder.encode("new"));
  assert.deepEqual(readDirNames(dst), [".", ".."]);
  assert.equal(inode(dst), original);
  assert.deepEqual(readDirNames(src), [".", "..", "child"]);
  assert.equal(inode(src), incoming);
  assert.equal(api.fd_close(dst), ERRNO.SUCCESS);
  assert.equal(api.fd_filestat_get(dst, 128), ERRNO.BADF);
});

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

test("the root survives normalized removal and held descriptors keep their unlinked nodes", () => {
  const { fs, host, openDir, openFile, readDirNames } = makeWasiSyscallHarness();
  const api = host.imports.wasi_snapshot_preview1;
  const original = fs.nodes.get("/");
  function invoke(operation, path, fd = 3) {
    const bytes = encoder.encode(path);
    host.bytes().set(bytes, 1000);
    return api[operation](fd, 1000, bytes.length);
  }
  for (const path of ["/", ".", "x/..", "/../"]) {
    const stamp = original.mtimeNs;
    assert.equal(invoke("path_remove_directory", path), ERRNO.INVAL);
    assert.equal(fs.deleteNode(path), false);
    assert.equal(fs.nodes.get("/"), original);
    assert.equal(original.mtimeNs, stamp);
  }
  assert.throws(() => fs.writeFile("/", encoder.encode("1")), { name: "TypeError", message: "Cannot write a directory as a file" });
  fs.mkdirs("/work");
  fs.writeFile("/work/a", encoder.encode("abc"));
  const dir = openDir("/work");
  const file = openFile("/work/a");
  assert.equal(invoke("path_remove_directory", "/"), ERRNO.INVAL);
  assert.equal(invoke("path_remove_directory", "/work"), ERRNO.NOTEMPTY);
  assert.equal(fs.deleteNode("/work"), false);
  assert.equal(invoke("path_remove_directory", "/work/a"), ERRNO.NOTDIR);
  assert.equal(invoke("path_unlink_file", "/work"), ERRNO.ISDIR);
  assert.equal(invoke("path_unlink_file", "a", dir), ERRNO.SUCCESS);
  assert.equal(invoke("path_unlink_file", "a", dir), ERRNO.NOENT);
  assert.equal(invoke("path_remove_directory", "/work"), ERRNO.SUCCESS);
  assert.equal(invoke("path_remove_directory", "/work"), ERRNO.NOENT);
  fs.writeFile("/work/a", encoder.encode("replacement"));
  assert.equal(invoke("path_unlink_file", "a", dir), ERRNO.BADF);
  assert.equal(invoke("path_remove_directory", ".", dir), ERRNO.BADF);
  assert.equal(fs.readFileText("/work/a"), "replacement");
  assert.deepEqual(readDirNames(dir).filter(n => n !== "." && n !== ".."), []);
  host.view().setUint32(4000, 5000, true);
  host.view().setUint32(4004, 3, true);
  assert.equal(api.fd_read(file, 4000, 1, 6000), ERRNO.SUCCESS);
  assert.equal(host.view().getUint32(6000, true), 3);
  assert.equal(decoder.decode(host.bytes().subarray(5000, 5003)), "abc");
  assert.equal(api.fd_close(file), ERRNO.SUCCESS);
  assert.equal(api.fd_close(dir), ERRNO.SUCCESS);
  assert.equal(fs.nodes.get("/"), original);
});

// Include backing stores and application-owned containers. The WebAssembly
// memory measurement belongs to the reactor workload.
function retainedHostState(host) {
  const seen = new Set();
  let bytes = 0;
  function visit(value) {
    if (typeof value === "string") bytes += value.length;
    if (!value || typeof value !== "object" || seen.has(value) || value instanceof WebAssembly.Memory) return;
    seen.add(value);
    if (ArrayBuffer.isView(value)) return visit(value.buffer);
    if (value instanceof ArrayBuffer) bytes += value.byteLength;
    if (value instanceof Map) for (const [key, item] of value) { visit(key); visit(item); }
    if (value instanceof Set) for (const item of value) visit(item);
    for (const key of Reflect.ownKeys(value)) visit(value[key]);
  }
  visit(host);
  return [seen.size, bytes];
}

test("host retirement releases namespace entries, descriptors and truncated payloads", () => {
  const { host, fs, openFile } = makeWasiSyscallHarness();
  const { fd_close, path_open } = host.imports.wasi_snapshot_preview1;
  const baseline = retainedHostState(makeWasiSyscallHarness().host);
  for (let i = 0; i < 1000; i++) {
    const path = "/tmp-" + i;
    const node = fs.writeFile(path, new Uint8Array(32));
    const fd = openFile(path);
    assert.equal(fd, 4);
    assert.equal(fs.deleteNode(path), true);
    assert.equal(host.fds.get(fd).node, node);
    fs.writeFile(path, new Uint8Array(1));
    assert.notEqual(host.fds.get(fd).node, fs.nodes.get(path));
    assert.equal(fd_close(fd), ERRNO.SUCCESS);
    assert.equal(fs.deleteNode(path), true);
    assert.deepEqual(retainedHostState(host), baseline);
  }
  const retired = fs.writeFile("/huge", new Uint8Array(4 * 1024 * 1024));
  const held = openFile("/huge");
  host.bytes().set(encoder.encode("/huge"), 1024);
  assert.equal(path_open(3, 0, 1024, 5, 8, 0n, 0n, 0, 40), ERRNO.SUCCESS);
  assert.equal(host.fds.get(held).node, retired);
  assert.equal(retired.size, 0);
  assert.equal(retired.data.byteLength, 0);
  assert.equal(fs.readFileText("/huge"), "");
  fs.writeFile("/huge", encoder.encode("after"));
  assert.equal(decoder.decode(host.fds.get(held).node.data), "after");
  assert.equal(fd_close(host.view().getUint32(40, true)), ERRNO.SUCCESS);
  assert.equal(fd_close(held), ERRNO.SUCCESS);
  fs.deleteNode("/huge");
  assert.deepEqual(retainedHostState(host), baseline);
  host.retired = [retired];
  assert.notDeepEqual(retainedHostState(host), baseline);
  delete host.retired;
  assert.deepEqual(retainedHostState(host), baseline);
});

test("the last generation, inode and descriptor fail closed before wrap or truncation", () => {
  const { host, fs, openFile } = makeWasiSyscallHarness();
  const api = host.imports.wasi_snapshot_preview1;
  assert.equal(api.fd_close(3), ERRNO.BADF);
  assert.equal(api.fd_close(4), ERRNO.BADF);
  assert.equal(host.fds.get(3).node, fs.nodes.get("/"));
  fs.nextIno = Number.MAX_SAFE_INTEGER;
  const last = fs.writeFile("/last", encoder.encode("ok"));
  assert.equal(last.ino, Number.MAX_SAFE_INTEGER);
  assert.throws(() => fs.writeFile("/past", new Uint8Array()), { name: "RangeError", message: "VFS inode exhausted" });
  assert.equal(fs.nodes.has("/past"), false);
  host.nextFd = 0x7fffffff;
  const fd = openFile("/last");
  assert.equal(fd, 0x7fffffff);
  host.bytes().set(encoder.encode("/last"), 2048);
  assert.equal(api.path_open(3, 0, 2048, 5, 8, 0n, 0n, 0, 40), ERRNO.MFILE);
  host.bytes().set(encoder.encode("/past"), 2048);
  assert.equal(api.path_open(3, 0, 2048, 5, 1, 0n, 0n, 0, 40), ERRNO.MFILE);
  assert.equal(fs.nodes.has("/past"), false);
  assert.equal(fs.readFileText("/last"), "ok");
  assert.equal(api.fd_close(fd), ERRNO.SUCCESS);
  assert.equal(openFile("/last"), fd);
  fs.clockNs = 0xffffffffffffffffn - 1000000n;
  fs.writeFile("/last", encoder.encode("final"));
  assert.equal(last.mtimeNs, 0xffffffffffffffffn);
  assert.throws(() => fs.writeFile("/last", encoder.encode("past")), { name: "RangeError", message: "VFS generation exhausted" });
  assert.throws(() => fs.renameNode("/last", "/past"), { name: "RangeError", message: "VFS generation exhausted" });
  assert.equal(fs.readFileText("/last"), "final");
  assert.equal(fs.nodes.has("/past"), false);
  assert.equal(fs.deleteNode("/missing"), false);
  assert.throws(() => fs.deleteNode("/last"), { name: "RangeError", message: "VFS generation exhausted" });
  assert.equal(fs.nodes.get("/last"), last);
});

test("fd_pread reads a final byte and treats a high-bit WASI offset as past EOF", () => {
  const { fs, host, openFile } = makeWasiSyscallHarness();
  const { fd_pread } = host.imports.wasi_snapshot_preview1;
  fs.writeFile("/src", encoder.encode("abc"));
  const fd = openFile("/src");
  const view = host.view();
  view.setUint32(0, 32, true);
  view.setUint32(4, 4, true);
  function pread(offset, expected) {
    host.bytes().fill(0xaa, 32, 36);
    view.setUint32(8, 99, true);
    assert.equal(fd_pread(fd, 0, 1, offset, 8), ERRNO.SUCCESS);
    assert.equal(view.getUint32(8, true), expected.length);
    assert.equal(host.string(32, expected.length), expected);
    assert.deepEqual(host.bytes().slice(32 + expected.length, 36), new Uint8Array(4 - expected.length).fill(0xaa));
    assert.equal(host.fds.get(fd).pos, 0);
  }
  pread(0n, "abc");
  pread(2n, "c");
  // JS receives Wasm i64 arguments as signed BigInts.
  for (const offset of [3n, 4n, (1n << 63n) - 1n, -(1n << 63n), -1n]) pread(offset, "");
  assert.equal(fd_pread(99, 0, 1, -1n, 8), ERRNO.BADF);
  assert.equal(fd_pread(3, 0, 1, 0n, 8), ERRNO.ISDIR);
});

test("fd_readdir ends at the first missing entry and treats a high-bit cookie as unsigned", () => {
  const { fs, host, readDirNames } = makeWasiSyscallHarness();
  const { fd_readdir } = host.imports.wasi_snapshot_preview1;
  fs.writeFile("/a", new Uint8Array());
  assert.deepEqual(readDirNames(3), [".", "..", "a"]);
  assert.equal(fd_readdir(3, 32, 32, 2n, 0), ERRNO.SUCCESS);
  assert.equal(host.view().getUint32(0, true), 25);
  assert.equal(host.view().getBigUint64(32, true), 3n);
  assert.equal(host.string(56, 1), "a");
  for (const cookie of [3n, 4n, (1n << 63n) - 1n, -(1n << 63n), -1n]) {
    host.bytes().fill(0xaa, 32, 64);
    host.view().setUint32(0, 99, true);
    assert.equal(fd_readdir(3, 32, 32, cookie, 0), ERRNO.SUCCESS);
    assert.equal(host.view().getUint32(0, true), 0);
    assert.deepEqual(host.bytes().slice(32, 64), new Uint8Array(32).fill(0xaa));
  }
  assert.equal(fd_readdir(99, 32, 32, -1n, 0), ERRNO.BADF);
});

test("path_open refuses a directory-only create before allocating a file or advancing a generation", () => {
  const { fs, host, writePath } = makeWasiSyscallHarness();
  const api = host.imports.wasi_snapshot_preview1;
  const create = 1, directory = 2, exclusive = 4;
  const root = fs.nodes.get("/");
  const parent = fs.mkdirs("/src");
  fs.writeFile("/src/file", encoder.encode("held"));
  const snapshot = () => [fs.clockNs, parent.mtimeNs, root.mtimeNs, fs.nextIno,
    host.nextFd, [...host.fds.keys()], fs.children("/src"), host.view().getUint32(0, true)];
  const open = (path, flags) => api.path_open(3, 0, ...writePath(path), flags, 0n, 0n, 0, 0);
  host.view().setUint32(0, 99, true);
  const initial = snapshot();
  assert.equal(open("/src/missing", directory), ERRNO.NOENT);
  assert.equal(open("/src/missing", create | directory), ERRNO.NOTDIR);
  assert.deepEqual(snapshot(), initial);
  assert.equal(open("/src/missing", create | directory | exclusive), ERRNO.NOTDIR);
  assert.equal(open("/src/file", directory), ERRNO.NOTDIR);
  assert.equal(open("/src/file", create | exclusive), ERRNO.EXIST);
  assert.equal(open("/src/file/sub", create), ERRNO.NOTDIR);
  assert.equal(open("/missing/sub", create), ERRNO.NOENT);
  assert.equal(api.path_create_directory(3, ...writePath("/src/file/sub")), ERRNO.NOTDIR);
  assert.equal(api.path_create_directory(3, ...writePath("/missing/sub")), ERRNO.NOENT);
  assert.equal(api.path_create_directory(3, ...writePath("/src")), ERRNO.EXIST);
  assert.deepEqual(snapshot(), initial);
  assert.equal(fs.readFileText("/src/file"), "held");
  assert.equal(open("/src", directory), ERRNO.SUCCESS);
  assert.equal(host.view().getUint32(0, true), 4);
  assert.equal(open("/src/missing", create), ERRNO.SUCCESS);
  assert.equal(host.view().getUint32(0, true), 5);
  assert.equal(fs.readFileText("/src/missing"), "");
  assert.ok(parent.mtimeNs > initial[1]);
  assert.equal(parent.mtimeNs, root.mtimeNs);
});

test("fd_write publishes the triggering byte on growth and stamps the same open inode", () => {
  const { fs, host, openFile } = makeWasiSyscallHarness();
  const { fd_write, fd_filestat_get } = host.imports.wasi_snapshot_preview1;
  const node = fs.writeFile("/a", encoder.encode("ab"));
  const fd = openFile("/a");
  const first = node.data;
  const rootStamp = fs.nodes.get("/").mtimeNs;
  function write(text) {
    const before = node.mtimeNs;
    host.bytes().set(encoder.encode(text), 32);
    host.view().setUint32(0, 32, true);
    host.view().setUint32(4, text.length, true);
    assert.equal(fd_write(fd, 0, 1, 8), ERRNO.SUCCESS);
    assert.equal(host.view().getUint32(8, true), text.length);
    assert.equal(host.fds.get(fd).node, node);
    assert.ok(node.mtimeNs > before);
    assert.equal(fd_filestat_get(fd, 64), ERRNO.SUCCESS);
    assert.equal(host.view().getBigUint64(112, true), node.mtimeNs);
    assert.equal(fs.nodes.get("/").mtimeNs, rootStamp);
  }
  write("xy");
  assert.equal(node.data, first);
  assert.equal(fs.readFileText("/a"), "xy");
  write("z");
  assert.notEqual(node.data, first);
  assert.equal(fs.readFileText("/a"), "xyz");
  assert.equal(host.fds.get(fd).pos, 3);
  const grown = node.data;
  write("!");
  assert.equal(node.data, grown);
  assert.equal(fs.readFileText("/a"), "xyz!");
});

test("a WASI command unlinks a bundled file through the root preopen", async () => {
  const { fs, host } = makeWasiSyscallHarness();
  fs.loadBundle({ files: { "/a": "keep until the command starts" } });
  assert.equal(fs.readFileText("/a"), "keep until the command starts");
  // (data (i32.const 0) "a") and _start calling path_unlink_file(3, 0, 1).
  // An errno other than SUCCESS reaches unreachable.
  const module = await WebAssembly.compile(new Uint8Array([
    0, 97, 115, 109, 1, 0, 0, 0,
    1, 11, 2, 96, 3, 127, 127, 127, 1, 127, 96, 0, 0,
    2, 43, 1, 22, ...encoder.encode("wasi_snapshot_preview1"), 16, ...encoder.encode("path_unlink_file"), 0, 0,
    3, 2, 1, 1, 5, 3, 1, 0, 1,
    7, 19, 2, 6, ...encoder.encode("memory"), 2, 0, 6, ...encoder.encode("_start"), 0, 1,
    10, 16, 1, 14, 0, 65, 3, 65, 0, 65, 1, 16, 0, 4, 64, 0, 11, 11,
    11, 7, 1, 0, 65, 0, 11, 1, 97,
  ]));
  assert.equal(await host.run(module), 0);
  assert.equal(fs.readFileText("/a"), null);
});

test("editor renames update open paths and keep replaced handles detached across name reuse", () => {
  const { fs, host, openDir, openFile, readDirNames, writePath } = makeWasiSyscallHarness();
  const api = host.imports.wasi_snapshot_preview1;
  const src = fs.writeFile("/src/a", encoder.encode("x"));
  fs.mkdirs("/dst");
  const from = openDir("/src");
  const to = openDir("/dst");
  const child = openFile("/src/a");
  assert.equal(host.fds.get(from).path, "/src");
  assert.equal(fs.renameNode("/src", "/dst"), ERRNO.SUCCESS);
  assert.equal(host.fds.get(from).path, "/dst");
  assert.equal(host.fds.get(child).path, "/dst/a");
  assert.equal(host.fds.get(child).node, src);
  assert.deepEqual(readDirNames(from), [".", "..", "a"]);
  assert.deepEqual(readDirNames(to), [".", ".."]);
  assert.equal(api.path_filestat_get(from, 0, ...writePath("a"), 0), ERRNO.SUCCESS);
  assert.equal(api.path_filestat_get(to, 0, ...writePath("a"), 0), ERRNO.BADF);
  assert.equal(fs.renameNode("/dst", "/next"), ERRNO.SUCCESS);
  fs.writeFile("/dst/new", encoder.encode("replacement"));
  assert.equal(host.fds.get(child).path, "/next/a");
  assert.equal(api.path_filestat_get(to, 0, ...writePath("new"), 0), ERRNO.BADF);
  assert.equal(api.path_rename(to, ...writePath("new"), 3, ...writePath("/new")), ERRNO.BADF);
  assert.equal(api.path_rename(3, ...writePath("/next/a"), to, ...writePath("new")), ERRNO.BADF);
  assert.equal(fs.readFileText("/dst/new"), "replacement");
  assert.equal(fs.readFileText("/next/a"), "x");
});

test("editor writes through a file parent leave the original file and tree intact", () => {
  const { fs } = makeWasiSyscallHarness();
  fs.writeFile("/a", encoder.encode("one"));
  const before = fs.clockNs;
  for (const action of [() => fs.mkdirs("/a/b"), () => fs.writeFile("/a/b", new Uint8Array())]) {
    assert.throws(action, { name: "TypeError", message: "Cannot use a file as a directory" });
    assert.equal(fs.clockNs, before);
    assert.equal(fs.readFileText("/a"), "one");
    assert.equal(fs.nodes.has("/a/b"), false);
  }
});

test("generation capabilities reflect the actual filesystem and override caller flags", () => {
  for (const [fs, enabled] of [[new MemoryFileSystem(), 1], [{ nodes: new Map() }, 0]]) {
    const other = 1 - enabled;
    const env = { KEEP: "set", CRYSTAL_WASI_VFS_GENERATIONS: other, CRYSTAL_WASI_TREE_GENERATIONS: other };
    const host = new WasiHost({ args: [], env, fs });
    assert.deepEqual(host.env, ["KEEP=set", "CRYSTAL_WASI_VFS_GENERATIONS=" + enabled, "CRYSTAL_WASI_TREE_GENERATIONS=" + enabled]);
    assert.equal(env.CRYSTAL_WASI_VFS_GENERATIONS, other);
    assert.equal(env.CRYSTAL_WASI_TREE_GENERATIONS, other);
  }
});

test("a past-end guest buffer cannot create a file or write a truncated source", () => {
  const { host, fs, writePath, openFile } = makeWasiSyscallHarness();
  const api = host.imports.wasi_snapshot_preview1;
  const end = host.memory.buffer.byteLength;
  const before = fs.clockNs;
  assert.throws(() => api.path_open(3, 0, ...writePath("/new"), 1, 0n, 0n, 0, end - 3), RangeError);
  assert.equal(fs.nodes.has("/new"), false);
  assert.equal(fs.clockNs, before);
  assert.equal(host.fds.size, 4);
  assert.equal(host.nextFd, 4);
  assert.throws(() => api.random_get(end - 1, 2), RangeError);
  const file = fs.writeFile("/src", encoder.encode("abc"));
  const stamp = file.mtimeNs;
  const fd = openFile("/src");
  host.view().setUint32(0, end - 1, true);
  host.view().setUint32(4, 2, true);
  assert.throws(() => api.fd_write(fd, 0, 1, 8), RangeError);
  assert.equal(fs.readFileText("/src"), "abc");
  assert.equal(file.mtimeNs, stamp);
  assert.equal(host.fds.get(fd).pos, 0);
  host.view().setUint32(4, 1, true);
  host.view().setUint8(end - 1, 122);
  assert.equal(api.fd_write(fd, 0, 1, 8), ERRNO.SUCCESS);
  assert.equal(fs.readFileText("/src"), "zbc");
  assert.equal(host.fds.get(fd).pos, 1);
});

test("a missing payload leaves a current file unchanged and accepts an empty replacement", () => {
  const { fs } = makeWasiSyscallHarness();
  const node = fs.writeFile("/src", encoder.encode("abc"));
  const before = fs.clockNs;
  for (const path of ["/src", "/missing"]) {
    assert.throws(() => fs.writeFile(path), { name: "TypeError", message: "File bytes are required" });
    assert.throws(() => fs.writeFile(path, null), { name: "TypeError", message: "File bytes are required" });
    assert.equal(fs.clockNs, before);
    assert.equal(fs.readFileText("/src"), "abc");
    assert.equal(fs.nodes.has("/missing"), false);
  }
  fs.writeFile("/src", new Uint8Array());
  assert.equal(fs.readFileText("/src"), "");
  assert.ok(node.mtimeNs > before);
});

test("past-end result slots preserve the position, file and read destination", () => {
  const { host, fs, openFile } = makeWasiSyscallHarness();
  const { fd_read, fd_pread, fd_readdir, fd_write, fd_seek } = host.imports.wasi_snapshot_preview1;
  const end = host.memory.buffer.byteLength;
  const node = fs.writeFile("/a", encoder.encode("abc"));
  const fd = openFile("/a");
  const before = node.mtimeNs;
  host.view().setUint32(0, 16, true);
  host.view().setUint32(4, 1, true);
  host.view().setUint8(16, 120);
  assert.throws(() => fd_write(fd, 0, 1, end - 3), RangeError);
  assert.equal(host.fds.get(fd).pos, 0);
  assert.equal(fs.readFileText("/a"), "abc");
  assert.equal(node.mtimeNs, before);
  assert.throws(() => fd_read(fd, 0, 1, end - 3), RangeError);
  assert.equal(host.fds.get(fd).pos, 0);
  assert.equal(host.view().getUint8(16), 120);
  assert.throws(() => fd_pread(fd, 0, 1, 0n, end - 3), RangeError);
  assert.equal(host.view().getUint8(16), 120);
  assert.throws(() => fd_readdir(3, 16, 25, 0n, end - 3), RangeError);
  assert.equal(host.view().getUint8(16), 120);
  assert.throws(() => fd_seek(fd, 1n, 0, end - 7), RangeError);
  assert.equal(host.fds.get(fd).pos, 0);
  assert.equal(fd_read(fd, 0, 1, end - 4), ERRNO.SUCCESS);
  assert.equal(host.view().getUint32(end - 4, true), 1);
  assert.equal(host.view().getUint8(16), 97);
  assert.equal(host.fds.get(fd).pos, 1);
});

test("fd_write refuses a missing or past-end second vector before writing the first chunk", () => {
  for (const append of [0, 1]) {
    const { host, fs, writePath } = makeWasiSyscallHarness();
    const { path_open, fd_write } = host.imports.wasi_snapshot_preview1;
    const node = fs.writeFile("/src", encoder.encode("abc"));
    assert.equal(path_open(3, 0, ...writePath("/src"), 0, 0n, 0n, append, 0), ERRNO.SUCCESS);
    const view = host.view();
    const fd = view.getUint32(0, true);
    const end = view.byteLength;
    const stamp = node.mtimeNs;
    const initial = node.data;
    // The first vector is valid. The next starts at the last byte.
    view.setUint8(64, 120);
    view.setUint8(end - 1, 121);
    view.setUint32(16, 64, true);
    view.setUint32(20, 1, true);
    view.setUint32(24, end - 1, true);
    view.setUint32(28, 2, true);
    view.setUint32(8, 99, true);
    function unchanged() {
      assert.equal(fs.readFileText("/src"), "abc");
      assert.equal(node.data, initial);
      assert.equal(node.mtimeNs, stamp);
      assert.equal(fs.clockNs, stamp);
      assert.equal(host.fds.get(fd).pos, 0);
      assert.equal(view.getUint32(8, true), 99);
    }
    unchanged();
    assert.throws(() => fd_write(fd, 16, 2, 8), error => {
      unchanged();
      assert.equal(error.message, "WASI write buffer exceeds guest memory");
      return error instanceof RangeError;
    });
    // The last complete descriptor has no following descriptor.
    view.setUint32(end - 8, 64, true);
    view.setUint32(end - 4, 1, true);
    assert.throws(() => fd_write(fd, end - 8, 2, 8), RangeError);
    unchanged();
    view.setUint8(end - 1, 121);
    view.setUint32(28, 1, true);
    assert.equal(fd_write(fd, 16, 2, 8), ERRNO.SUCCESS);
    assert.equal(view.getUint32(8, true), 2);
    assert.equal(fs.readFileText("/src"), append ? "abcxy" : "xyc");
    assert.equal(host.fds.get(fd).pos, append ? 5 : 2);
    assert.ok(node.mtimeNs > stamp);
  }
});

test("a refused bundle preserves live files, implicit parents, handles and generation stamps", () => {
  const { fs, host, openFile } = makeWasiSyscallHarness();
  const file = fs.writeFile("/work/held.cr", encoder.encode("before"));
  const fd = openFile(file.path);
  const initial = [fs.clockNs, fs.nextIno, file.mtimeNs, [...fs.nodes.keys()]];
  const prefix = { "/work/held.cr": "after", "/new/a": "early" };
  for (const [bundle, message] of [
    [null, "Bundle files must map paths to text"],
    [{}, "Bundle files must map paths to text"],
    ...[null, [], "text", 1, new Map()].map(files => [{ files }, "Bundle files must map paths to text"]),
    ...[null, {}, "/new"].map(dirs => [{ files: prefix, dirs }, "Bundle dirs must be an array"]),
    ...[null, "relative", "/a/../b", "/a//b", "/a/", "/a\0b"].map(path =>
      [{ files: prefix, dirs: ["/first", path] }, "Bundle paths must be absolute and normalized"]),
    [{ files: { ...prefix, "relative": "" } }, "Bundle paths must be absolute and normalized"],
    ...[null, 5, {}, []].map(value =>
      [{ files: { ...prefix, "/x": value }, dirs: ["/first"] }, "Bundle file must contain text: /x"]),
    [{ files: { ...prefix, "/work": "" } }, "Cannot write a directory as a file: /work"],
    [{ files: { "/work": "", ...prefix } }, "Cannot write a directory as a file: /work"],
    [{ files: { ...prefix, "/": "" } }, "Cannot write a directory as a file: /"],
    [{ files: prefix, dirs: ["/first", "/new/a"] }, "Cannot use a file as a directory: /new/a"],
    [{ files: prefix, dirs: ["/first", "/work/held.cr/sub"] }, "Cannot use a file as a directory: /work/held.cr"],
    [{ files: { ...prefix, "/new": "" } }, "Cannot use a file as a directory: /new"],
    [{ files: { "/new": "", ...prefix } }, "Cannot use a file as a directory: /new"],
    [{ files: { "/new/a": "", "/work/held.cr/sub": "" } }, "Cannot use a file as a directory: /work/held.cr"],
  ]) {
    assert.throws(() => fs.loadBundle(bundle), { name: "TypeError", message });
    assert.deepEqual([fs.clockNs, fs.nextIno, file.mtimeNs, [...fs.nodes.keys()]], initial);
    assert.equal(host.fds.get(fd).node, file);
    assert.equal(fs.readFileText(file.path), "before");
  }
  assert.deepEqual(fs.loadBundle({ dirs: ["/new", "/new"], files: prefix }), { files: 2, bytes: 10 });
  assert.equal(host.fds.get(fd).node, file);
  assert.equal(fs.readFileText(file.path), "after");
  assert.equal(fs.readFileText("/new/a"), "early");
});

test("bundle admission counts unique implicit parents before spending the last inode or generation", () => {
  for (const counter of ["inode", "generation"]) {
    const fs = new MemoryFileSystem();
    const held = fs.writeFile("/held", encoder.encode("old"));
    // Two new directories and two new files fit. Rewriting the old file
    // also needs one tick but keeps its inode.
    if (counter === "inode") fs.nextIno = Number.MAX_SAFE_INTEGER - 3;
    else fs.clockNs = 0xffffffffffffffffn - 5n * 1000000n;
    const files = { "/held": "new", "/a/b/c": "c", "/a/b/d": "d" };
    const before = [fs.clockNs, fs.nextIno, held.mtimeNs];
    assert.throws(() => fs.loadBundle({ dirs: ["/a/b"], files: { ...files, "/extra": "" } }),
      { name: "RangeError", message: "VFS " + counter + " exhausted" });
    assert.deepEqual([fs.clockNs, fs.nextIno, held.mtimeNs], before);
    assert.equal(fs.nodes.size, 2);
    assert.equal(fs.readFileText("/held"), "old");
    assert.deepEqual(fs.loadBundle({ dirs: ["/a/b"], files }), { files: 3, bytes: 5 });
    assert.equal(fs.readFileText("/held"), "new");
    assert.equal(fs.nodes.size, 6);
    assert.equal(fs.nodes.get("/held"), held);
    assert.throws(() => fs.loadBundle({ files: { "/past": "" } }), { message: "VFS " + counter + " exhausted" });
    assert.equal(fs.nodes.size, 6);
  }
});

test("writeFile accepts bytes and refuses coercions before making any directory", () => {
  const fs = new MemoryFileSystem();
  const source = Uint8Array.of(65, 66);
  const held = fs.writeFile("/held", source.buffer);
  source.fill(0);
  const before = [fs.clockNs, fs.nextIno, held.mtimeNs];
  for (const invalid of ["hello", 0, {}, [], new DataView(source.buffer), new Uint16Array(2), null, undefined]) {
    for (const path of ["/held", "/absent/path"]) {
      assert.throws(() => fs.writeFile(path, invalid), { name: "TypeError", message: "File bytes are required" });
      assert.deepEqual([fs.clockNs, fs.nextIno, held.mtimeNs], before);
      assert.equal(fs.nodes.has("/absent"), false);
      assert.equal(fs.readFileText("/held"), "AB");
    }
  }
  assert.equal(fs.writeFile("/held", new ArrayBuffer(0)), held);
  assert.equal(fs.readFileText("/held"), "");
  assert.equal(fs.writeFile("/held", encoder.encode("ok")), held);
  assert.equal(fs.readFileText("/held"), "ok");
});

test("directory write requests leave descriptors, iovecs, cursors and output slots intact", () => {
  const { fs, host, writePath, openDir, readDirNames } = makeWasiSyscallHarness();
  const api = host.imports.wasi_snapshot_preview1;
  const create = 1, directory = 2, truncate = 8, write = 64n;
  fs.writeFile("/d/item", encoder.encode("abc"));
  const fd = openDir("/d");
  const before = [host.nextFd, host.fds.size, fs.clockNs, fs.nextIno];
  host.view().setUint32(32, 0xdecafbad, true);
  for (const [flags, rights] of [[create, 0n], [truncate, 0n], [0, write], [directory, write], [create | truncate, write]]) {
    assert.equal(api.path_open(3, 0, ...writePath("/d"), flags, rights, 0n, 0, 32), ERRNO.ISDIR);
    assert.equal(host.view().getUint32(32, true), 0xdecafbad);
    assert.deepEqual([host.nextFd, host.fds.size, fs.clockNs, fs.nextIno], before);
  }
  host.view().setUint32(40, 60, true);
  host.view().setUint32(44, 1, true);
  host.bytes()[60] = 120;
  for (const handle of [3, fd]) {
    assert.equal(api.fd_write(handle, 40, 1, 32), ERRNO.ISDIR);
    assert.equal(host.view().getUint32(32, true), 0xdecafbad);
    assert.equal(host.bytes()[60], 120);
    assert.deepEqual([host.nextFd, host.fds.size, fs.clockNs, fs.nextIno], before);
  }
  assert.equal(api.fd_write(0, 40, 1, 32), ERRNO.BADF);
  assert.deepEqual(readDirNames(fd), [".", "..", "item"]);
  assert.equal(api.path_open(3, 0, ...writePath("/d/item"), 0, write, 0n, 0, 32), ERRNO.SUCCESS);
  const writable = host.view().getUint32(32, true);
  assert.equal(api.fd_write(writable, 40, 1, 32), ERRNO.SUCCESS);
  assert.equal(host.view().getUint32(32, true), 1);
  assert.equal(fs.readFileText("/d/item"), "xbc");
});
