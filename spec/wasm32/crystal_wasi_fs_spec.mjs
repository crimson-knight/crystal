// node --test spec/wasm32/crystal_wasi_fs_spec.mjs
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import fsNode from "node:fs";
import os from "node:os";
import path from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";
import * as crystalWasi from "../../samples/wasm/frontend/crystal_wasi.mjs";
import { ERRNO, MemoryFileSystem, WasiHost } from "../../samples/wasm/frontend/crystal_wasi.mjs";

const SPEC_DIR = path.dirname(fileURLToPath(import.meta.url));
const REPO_ROOT = path.resolve(SPEC_DIR, "../..");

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

test("only VFS mutations change stamped bytes, including equal-length writes", () => {
  const { fs, host } = makeWasiSyscallHarness();
  assert.ok(host.env.includes("CRYSTAL_WASI_VFS_GENERATIONS=1"));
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

// Minimal 52-byte WASI reactor module exporting `memory` (initial: 1 page, max: 4 pages)
// and `_initialize` (`() -> ()`).
const MINIMAL_REACTOR_WASM = new Uint8Array([
  0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00,
  0x01, 0x04, 0x01, 0x60, 0x00, 0x00,
  0x03, 0x02, 0x01, 0x00,
  0x05, 0x04, 0x01, 0x01, 0x01, 0x04,
  0x07, 0x18, 0x02,
  0x06, 0x6d, 0x65, 0x6d, 0x6f, 0x72, 0x79, 0x02, 0x00,
  0x0b, 0x5f, 0x69, 0x6e, 0x69, 0x74, 0x69, 0x61, 0x6c, 0x69, 0x7a, 0x65, 0x00, 0x00,
  0x0a, 0x04, 0x01, 0x02, 0x00, 0x0b,
]);

test("WasiHost.instantiateReactor restoreMemory zeroes grown tail pages after linear-memory growth", async () => {
  const host = new WasiHost({
    args: ["reactor-test"],
    env: {},
    fs: new MemoryFileSystem(),
    stdout: () => {},
    stderr: () => {},
  });
  const module = new WebAssembly.Module(MINIMAL_REACTOR_WASM);
  const reactor = await host.instantiateReactor(module);
  const memory = reactor.instance.exports.memory;

  const initialBytes = new Uint8Array(memory.buffer);
  assert.equal(initialBytes.byteLength, 65536);
  initialBytes.set([0x11, 0x22, 0x33, 0x44], 0);
  initialBytes[65535] = 0x7f;

  const snapshot = reactor.snapshotMemory();
  assert.equal(snapshot.byteLength, 65536);

  // Simulate an aborted incremental check that grew linear memory by 2 pages
  // and dirtied both the original page and the newly grown pages.
  memory.grow(2);
  const grownBytes = new Uint8Array(memory.buffer);
  assert.equal(grownBytes.byteLength, 196608);
  grownBytes.fill(0xff, 0, 16);
  grownBytes.fill(0xaa, 65536);

  reactor.restoreMemory(snapshot);

  const restored = new Uint8Array(memory.buffer);
  assert.deepEqual([...restored.subarray(0, 4)], [0x11, 0x22, 0x33, 0x44]);
  assert.equal(restored[65535], 0x7f);
  assert.equal(restored[65536], 0);
  assert.equal(restored[131072], 0);
  assert.equal(restored[196607], 0);
  for (let i = 65536; i < restored.byteLength; i++) {
    if (restored[i] !== 0) {
      assert.fail(`expected grown tail byte at offset ${i} to be zeroed, got 0x${restored[i].toString(16)}`);
    }
  }
});

test("restoreLinearMemory computes 65536 pages at the 4 GiB boundary without 32-bit shift wrap", () => {
  assert.equal(typeof crystalWasi.restoreLinearMemory, "function");

  const FOUR_GIB = 4_294_967_296;
  let grownDelta = 0;
  const smallMemory = {
    buffer: new ArrayBuffer(65536),
    grow(delta) {
      grownDelta = delta;
      throw new RangeError("stop-after-page-delta-check");
    },
  };
  assert.throws(
    () => crystalWasi.restoreLinearMemory(smallMemory, { byteLength: FOUR_GIB }),
    /stop-after-page-delta-check/,
  );
  assert.equal(grownDelta, 65535);
});

test("scripts/build_wasm_frontend.sh quotes its Python heredoc, escapes quote/backslash metadata via env, and verifies frontend_reactor_spec.mjs", () => {
  const scriptPath = path.join(REPO_ROOT, "scripts", "build_wasm_frontend.sh");
  const scriptText = fsNode.readFileSync(scriptPath, "utf8");

  assert.equal(
    /<<\s*PY\b/.test(scriptText),
    false,
    "expected scripts/build_wasm_frontend.sh to avoid unquoted <<PY heredocs",
  );
  assert.match(scriptText, /frontend_reactor_spec\.mjs/);

  // Extract the manifest-writer command block ending at `.build/wasm-build-manifest.json` .. `PY`
  // and execute it with quotes and backslashes in BOOTSTRAP_VERSION_LINE.
  const lines = scriptText.split("\n");
  const startIndex = lines.findIndex((line) => line.includes(".build/wasm-build-manifest.json") && line.includes("python3"));
  assert.notEqual(startIndex, -1, "could not locate manifest-writer python3 invocation");
  // Include any contiguous preceding variable-assignment continuation lines (`VAR=... \`).
  let blockStart = startIndex;
  while (blockStart > 0 && lines[blockStart - 1].trimEnd().endsWith("\\")) {
    blockStart--;
  }
  const endIndex = lines.findIndex((line, idx) => idx > startIndex && line.trim() === "PY");
  assert.notEqual(endIndex, -1, "could not locate closing PY heredoc marker");
  const manifestBlock = lines.slice(blockStart, endIndex + 1).join("\n");

  const tmpDir = fsNode.mkdtempSync(path.join(os.tmpdir(), "wasm-manifest-heredoc-"));
  try {
    const stubBin = path.join(tmpDir, "bin");
    const buildDir = path.join(tmpDir, ".build");
    fsNode.mkdirSync(stubBin, { recursive: true });
    fsNode.mkdirSync(buildDir, { recursive: true });
    for (const tool of ["wasmtime", "wasm-opt"]) {
      const toolPath = path.join(stubBin, tool);
      fsNode.writeFileSync(toolPath, `#!/usr/bin/env bash\necho "${tool} stub 1.0"\n`, { mode: 0o755 });
    }

    const trickyVersion = 'Crystal 1.22.3 ("quoted"\\build)';
    const result = spawnSync("bash", ["-euo", "pipefail", "-c", manifestBlock], {
      cwd: tmpDir,
      encoding: "utf8",
      env: {
        ...process.env,
        PATH: `${stubBin}:${path.dirname(process.execPath)}:${process.env.PATH || ""}`,
        BROTLI_PRODUCED: "0",
        SOURCE_TREE_STAMP: "stamp-123",
        OPT_LEVEL: "--release",
        ACTUAL_BOOTSTRAP_SHA256: "boot-sha",
        BOOTSTRAP_VERSION_LINE: trickyVersion,
        BUILT_HOST_BIN_SHA256: "host-sha",
        LLVM_CONFIG_SHA256: "llvm-sha",
        LLVM_VER: "21.1.8",
        CRYSTAL_WASM_LD_SHA256: "ld-sha",
        CRYSTAL_WASM_OPT_SHA256: "opt-sha",
        WASMTIME_SHA256: "wt-sha",
        NODE_SHA256: "node-sha",
        GIT_HEAD_SHA: "deadbeef",
        FRONTEND_GIT_HEAD: "tested-revision",
      },
    });
    assert.equal(result.status, 0, `manifest writer failed:\n${result.stderr}`);
    const parsed = JSON.parse(fsNode.readFileSync(path.join(buildDir, "wasm-build-manifest.json"), "utf8"));
    assert.equal(parsed.tools.bootstrap_crystal_version, trickyVersion);
    assert.equal(parsed.git_head, "tested-revision");
  } finally {
    fsNode.rmSync(tmpDir, { recursive: true, force: true });
  }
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
  assert.throws(() => fs.writeFile("/", encoder.encode("1")), /directory/);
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
  fs.nextIno = Number.MAX_SAFE_INTEGER;
  const last = fs.writeFile("/last", encoder.encode("ok"));
  assert.equal(last.ino, Number.MAX_SAFE_INTEGER);
  assert.throws(() => fs.writeFile("/past", new Uint8Array()), /inode/);
  assert.equal(fs.nodes.has("/past"), false);
  host.nextFd = 0x7fffffff;
  const fd = openFile("/last");
  assert.equal(fd, 0x7fffffff);
  host.bytes().set(encoder.encode("/last"), 2048);
  assert.equal(api.path_open(3, 0, 2048, 5, 8, 0n, 0n, 0, 40), ERRNO.MFILE);
  assert.equal(fs.readFileText("/last"), "ok");
  assert.equal(api.fd_close(fd), ERRNO.SUCCESS);
  assert.equal(openFile("/last"), fd);
  fs.clockNs = 0xffffffffffffffffn - 1000000n;
  fs.writeFile("/last", encoder.encode("final"));
  assert.equal(last.mtimeNs, 0xffffffffffffffffn);
  assert.throws(() => fs.writeFile("/last", encoder.encode("past")), /generation/);
  assert.throws(() => fs.renameNode("/last", "/past"), /generation/);
  assert.equal(fs.readFileText("/last"), "final");
  assert.equal(fs.nodes.has("/past"), false);
});

test("reactor checkpoints require original descriptors and the owning instance", async () => {
  const { host, fs, openFile } = makeWasiSyscallHarness();
  const module = new WebAssembly.Module(MINIMAL_REACTOR_WASM);
  const instance = await host.instantiateReactor(module);
  const checkpoint = instance.snapshotMemory();
  fs.writeFile("/held", new Uint8Array(8));
  const fd = openFile("/held");
  assert.throws(() => instance.snapshotMemory(), /descriptor/);
  assert.throws(() => instance.restoreMemory(checkpoint), /descriptor/);
  host.imports.wasi_snapshot_preview1.fd_close(fd);
  instance.restoreMemory(checkpoint);
  const other = await makeWasiSyscallHarness().host.instantiateReactor(module);
  assert.throws(() => other.restoreMemory(checkpoint), /checkpoint/);
  const root = host.fds.get(3);
  host.fds.set(3, { ...root, node: { ...root.node } });
  assert.throws(() => instance.restoreMemory(checkpoint), /descriptor/);
  host.fds.set(3, root);
  instance.restoreMemory(checkpoint);
});

// Actual WebAssembly i64 and i32 boundaries, including signed host views.
// The cold and confirmation exports store different call markers at byte 4.
function decisionModule(decision) {
  const section = (id, bytes) => [id, bytes.length, ...bytes];
  const named = (name, kind, index) => [name.length, ...encoder.encode(name), kind, index];
  const body = code => [code.length + 2, 0, ...code, 11];
  const signed = [];
  for (;;) {
    const low = Number(decision & 127n);
    decision >>= 7n;
    const done = decision === (low & 64 ? -1n : 0n);
    signed.push(low | (done ? 0 : 128));
    if (done) break;
  }
  return new WebAssembly.Module(new Uint8Array([
    0, 97, 115, 109, 1, 0, 0, 0,
    ...section(1, [4, 96,0,0, 96,0,1,126, 96,0,1,127, 96,1,127,1,127]),
    ...section(3, [4, 0,1,2,3]),
    ...section(5, [1,0,1]),
    ...section(7, [5, ...named("memory", 2, 0), ...named("_initialize", 0, 0),
      ...named("crystal_frontend_try_warm", 0, 1), ...named("crystal_frontend_check", 0, 2),
      ...named("crystal_frontend_confirm", 0, 3)]),
    ...section(10, [4, ...body([]), ...body([66, ...signed]),
      ...body([65,4, 65,1, 54,2,0, 65,0]),
      ...body([65,4, 65,2, 54,2,0, 65,0, 32,0, 54,2,0, 65,0])]),
  ]));
}

test("managed decisions retain the exact unsigned confirmation count and choose one export", async () => {
  for (const code of [-1n, 0n, 1n, 2n, 3n, 4n, 4294967299n, 4294967300n]) {
    const { host } = makeWasiSyscallHarness();
    const reactor = await host.instantiateReactor(decisionModule(code));
    const first = reactor.instance;
    if (code < 0n || code > 4294967299n) {
      assert.throws(reactor.check, { name: "RangeError", message: "invalid frontend decision" });
      assert.equal(reactor.instance, first);
      assert.equal(host.view().getUint32(4, true), 0);
      continue;
    }
    assert.equal(reactor.check(), code <= 2n ? Number(code) : 0);
    assert.equal(reactor.instance === first, code === 0n);
    assert.equal(host.view().getUint32(4, true), code < 3n ? 0 : code === 3n ? 1 : 2);
    assert.equal(host.view().getUint32(0, true), code >= 4n ? Number(code - 4n) : 0);
  }
});
