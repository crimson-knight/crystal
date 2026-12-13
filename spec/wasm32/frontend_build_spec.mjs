import { brotliDecompressSync, gunzipSync } from "node:zlib";
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import { copyFileSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, utimesSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";

const repo = fileURLToPath(new URL("../..", import.meta.url));
const helper = join(repo, "scripts/wasm_frontend_host.sh");
const digest = bytes => createHash("sha256").update(bytes).digest("hex");

function fixture(t) {
  const root = mkdtempSync(join(tmpdir(), "frontend build-"));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  function run(script, env = {}) {
    return spawnSync("bash", ["-euo", "pipefail", "-c", 'source "$HELPER"\n' + script], {
      cwd: root, env: { ...process.env, HELPER: helper, ...env }, encoding: "utf8",
    });
  }
  return { root, run };
}

test("the committed tool pins reject a replaced executable despite a valid cached marker", t => {
  const { root, run } = fixture(t);
  const fake = join(root, "untrusted");
  const marker = join(root, ".sha256");
  writeFileSync(fake, "#!/bin/sh\ntouch executed\n", { mode: 0o755 });
  writeFileSync(marker, "3f1e1379894944531501a8ccc6b59c57f0c7a00fc136dd933f8a6b0c53515a88\n");
  for (const tool of ["llvm-config", "agent-crystal", "wasm-ld", "wasm-opt", "wasmtime", "node"]) {
    const result = run('frontend_platform=Darwin-arm64\nverified_frontend_pin "$TOOL" "$CANDIDATE"', {
      TOOL: tool, CANDIDATE: fake, HOST_CRYSTAL_SHA256: digest(readFileSync(fake)),
    });
    assert.equal(result.status, 1);
    assert.match(result.stderr, /SHA-256 mismatch/);
    assert.equal(existsSync(join(root, "executed")), false);
  }
  const missing = run("frontend_platform=Darwin-arm64\nverified_frontend_pin wasm-opt missing");
  assert.equal(missing.status, 1);
  assert.match(missing.stderr, /Missing executable/);
  const unknown = run("verified_frontend_pin unknown-tool untrusted");
  assert.equal(unknown.status, 1);
  assert.match(unknown.stderr, /Missing or ambiguous pin/);
});

test("frontend extraction refuses corrupted archive bytes before using an old marker", t => {
  const { root, run } = fixture(t);
  const archive = process.platform === "darwin"
    ? "3f1e1379894944531501a8ccc6b59c57f0c7a00fc136dd933f8a6b0c53515a88"
    : process.arch === "arm64"
      ? "4013cbcee8928abca015884e3f89d01804f6e1d9f40a4ea01dcdd0aba3e609f5"
      : "e487e0eac1f02a6739816c617270b033e5d3f8ca90439301fd0286460322fd76";
  const tools = join(root, "tools");
  mkdirSync(join(tools, "binaryen-release"), { recursive: true });
  writeFileSync(join(tools, "binaryen-release", ".sha256"), archive);
  writeFileSync(join(root, archive), "replaced");
  mkdirSync(join(tools, "archives"));
  writeFileSync(join(tools, "archives", archive), "replaced");
  for (const cache of [root, ""]) {
    const result = run('bash "$FETCH"', {
      FETCH: join(repo, "scripts/wasm32-tools.sh"), WASM32_ARCHIVE_CACHE: cache, WASM32_TOOLS_DIR: tools,
    });
    assert.equal(result.status, 1);
    assert.match(result.stderr, /binaryen-release: SHA-256 mismatch/);
    assert.equal(readFileSync(join(tools, "binaryen-release", ".sha256"), "utf8"), archive);
  }
});

test("a newer stale compiler is replaced only by a fresh bootstrap output carrying the source stamp", t => {
  const { root, run } = fixture(t);
  for (const dir of [".build", "bin", "lib", "src"]) mkdirSync(join(root, dir));
  copyFileSync(join(repo, "bin/crystal"), join(root, "bin/crystal"));
  const output = join(root, ".build/crystal");
  const stamp = join(root, ".build/.crystal-host.stamp");
  writeFileSync(join(root, "Makefile"), "llvm_ext:\n\t@true\ncrystal:\n\t@exit 19\n");
  writeFileSync(join(root, "src/VERSION"), "1.22.3\n");
  writeFileSync(join(root, "src/SOURCE_DATE_EPOCH"), "1700000000\n");
  const source = join(root, "src/input.cr");
  writeFileSync(source, "1\n");
  const stale = "#!/bin/sh\ntouch stale-ran\nexit 23\n";
  writeFileSync(output, stale, { mode: 0o755 });
  utimesSync(output, 2000000000, 2000000000);
  writeFileSync(stamp, "obsolete " + digest(stale));
  const bootstrap = [
    "#!/bin/bash", "set -eu", 'echo build >> "$ROOT/calls"',
    '[[ "$PWD" == "$stage/host" && "$1" == build && "$3" == -o ]]',
    'case "$TEST_MODE" in missing) exit 0 ;; wrong) CRYSTAL_CONFIG_BUILD_COMMIT=wrong ;; esac',
    'echo "#!/bin/sh" > "$4"',
    'echo "echo \\"Crystal 1.22.3 [$CRYSTAL_CONFIG_BUILD_COMMIT]\\"" >> "$4"',
    'chmod +x "$4"',
  ].join("\n");
  writeFileSync(join(root, "bootstrap"), bootstrap, { mode: 0o755 });
  function build(mode) {
    return run([
      'export ROOT="$PWD" HOST_CRYSTAL="$PWD/bootstrap" LLVM_CONFIG=/usr/bin/false NATIVE_LIB_PATH="$PWD/lib"',
      'export stage="$(mktemp -d "$PWD/.build/scoped.XXXXXX")"',
      'prepare_frontend_host "$stage"',
    ].join("\n"), { TEST_MODE: mode, ACTUAL_BOOTSTRAP_SHA256: digest(bootstrap), LLVM_CONFIG_SHA256: "fixture" });
  }
  for (const [mode, message] of [["missing", /did not produce/], ["wrong", /stamp mismatch/]]) {
    const failure = build(mode);
    assert.equal(failure.status, 1, failure.stderr);
    assert.match(failure.stderr, message);
    assert.equal(readFileSync(output, "utf8"), stale);
    assert.equal(readFileSync(stamp, "utf8"), "obsolete " + digest(stale));
  }
  const fresh = build("fresh");
  assert.equal(fresh.status, 0, fresh.stderr);
  const [sourceHash, binaryHash] = readFileSync(stamp, "utf8").trim().split(" ");
  assert.match(sourceHash, /^[a-f0-9]{64}$/);
  assert.equal(binaryHash, digest(readFileSync(output)));
  assert.ok(readFileSync(output, "utf8").includes(sourceHash));
  assert.equal(existsSync(join(root, "stale-ran")), false);
  assert.match(build("missing").stdout, /Reusing verified host/);
  writeFileSync(output, stale);
  assert.match(build("missing").stderr, /did not produce/);
  assert.equal(build("fresh").status, 0);
  writeFileSync(source, "2\n");
  assert.equal(build("fresh").status, 0);
  assert.ok(!readFileSync(stamp, "utf8").includes(sourceHash));
});

test("the verified Node runtime supplies both release encodings with no external compressor", t => {
  const { root, run } = fixture(t);
  const script = join(repo, "scripts/compress_wasm_frontend.mjs");
  const modules = ["command.wasm", "reactor.wasm"].map(name => join(root, name));
  const originals = [Buffer.from("command bytes"), Buffer.from("reactor bytes")];
  modules.forEach((path, i) => writeFileSync(path, originals[i]));
  const invoke = paths => spawnSync(process.execPath, [script, ...paths], {
    env: { PATH: root }, cwd: root, encoding: "utf8",
  });
  assert.match(invoke(modules.slice(0, 1)).stderr, /Expected the command and reactor paths/);
  const fake = join(root, "node");
  writeFileSync(fake, "#!/bin/sh\necho substituted > executed\n", { mode: 0o755 });
  const rejected = run('frontend_platform=Darwin-arm64\ncompress_frontend_modules "$PWD/node" "$COMPRESS" command.wasm reactor.wasm',
    { COMPRESS: script });
  assert.equal(rejected.status, 1);
  assert.match(rejected.stderr, /SHA-256 mismatch/);
  assert.equal(existsSync(join(root, "executed")), false);
  assert.equal(existsSync(modules[0] + ".br"), false);
  for (const name of ["gzip", "brotli"]) copyFileSync(fake, join(root, name));
  const result = invoke(modules);
  assert.equal(result.status, 0, result.stderr);
  assert.equal(existsSync(join(root, "executed")), false);
  modules.forEach((path, i) => {
    assert.deepEqual(gunzipSync(readFileSync(path + ".gz")), originals[i]);
    assert.deepEqual(brotliDecompressSync(readFileSync(path + ".br")), originals[i]);
  });
});

test("release host verification rejects incomplete, duplicated or changed tool inventories", t => {
  const { root, run } = fixture(t);
  const lock = join(repo, "scripts/wasm_frontend_host.lock");
  const source = readFileSync(lock, "utf8");
  const rows = source.trimEnd().split("\n").filter(line => line.startsWith("/"));
  for (const name of ["bash", "python3", "ruby", "perl", "make", "cc", "c++", "ld", "clang", "tar", "curl", "git"]) {
    assert.ok(rows.some(row => row.split(" ")[0].endsWith("/" + name)), name);
  }
  const inventory = join(root, "host.lock");
  for (const altered of ["", source + rows[0] + "\n", source.replace(rows[0], ""), source.replace(/[a-f0-9]{64}/, "0".repeat(64))]) {
    writeFileSync(inventory, altered);
    const result = run('verify_frontend_host_tools "$TEST_LOCK"', { TEST_LOCK: inventory });
    assert.notEqual(result.status, 0);
    assert.match(result.stderr, /host tool inventory SHA-256 mismatch/);
  }
});

test("a second release writer cannot enter another build's staging area", t => {
  const { root, run } = fixture(t);
  const claim = join(root, "active");
  assert.equal(run('claim_frontend_build "$CLAIM"', { CLAIM: claim }).status, 0);
  writeFileSync(join(claim, "owner"), "first");
  const result = run('claim_frontend_build "$CLAIM"', { CLAIM: claim });
  assert.notEqual(result.status, 0);
  assert.match(result.stderr, /already claimed/);
  assert.equal(readFileSync(join(claim, "owner"), "utf8"), "first");
});

test("the checkpoint audit rejects additional persistent state, dropped segments and table writes", t => {
  const { run } = fixture(t);
  const base = "(module\n (memory $0 1)\n (global $0 (mut i32) (i32.const 65536))\n";
  function audit(extra) {
    return run('printf "%s" "$WAT" | audit_frontend_checkpoint', { WAT: base + extra + "\n)\n" });
  }
  assert.equal(audit("").status, 0);
  for (const extra of [" (global $1 (mut i32) (i32.const 1))", " (table.set $0)", " (data.drop $1)",
    " (memory.init $0)", " (elem.drop $0)", " (memory $1 1)", " (table.init $0)"]) {
    const result = audit(extra);
    assert.notEqual(result.status, 0, extra);
    assert.match(result.stderr, /incompatible checkpoint/);
  }
  assert.notEqual(run("audit_frontend_checkpoint < /dev/null").status, 0);
});

test("release testing binds both staged modules and publication waits for a complete generation", t => {
  const { root, run } = fixture(t);
  const stage = join(root, "stage");
  const build = join(root, ".build");
  mkdirSync(stage);
  mkdirSync(build);
  const command = "crystal-frontend.wasm";
  const reactor = "crystal-frontend-reactor.wasm";
  const outputs = [command, reactor].flatMap(file => [file, file + ".gz", file + ".br"])
    .concat(["crystal-frontend", "wasm-build-manifest.json"]);
  for (const file of outputs) writeFileSync(join(build, file), "previous " + file);
  for (const file of outputs.slice(0, -1)) writeFileSync(join(stage, file), "new " + file);
  const env = { RELEASE: stage, BUILD: build, TEST_NODE: process.execPath,
    CRYSTAL_FRONTEND_COMMAND_WASM: "old-command", CRYSTAL_FRONTEND_REACTOR_WASM: "old-reactor" };
  const testModules = run(`test_frontend_modules "$RELEASE" "$TEST_NODE" -e 'console.log(process.env.CRYSTAL_FRONTEND_COMMAND_WASM, process.env.CRYSTAL_FRONTEND_REACTOR_WASM)'`, env);
  assert.equal(testModules.status, 0, testModules.stderr);
  assert.equal(testModules.stdout.trim(), join(stage, command) + " " + join(stage, reactor));
  const testFailure = run('test_frontend_modules "$RELEASE" "$TEST_NODE" -e "process.exit(9)"\npublish_frontend_release "$RELEASE" "$BUILD"', env);
  assert.equal(testFailure.status, 9);
  const publish = () => run('publish_frontend_release "$RELEASE" "$BUILD"', env);
  const incomplete = publish();
  assert.notEqual(incomplete.status, 0);
  assert.match(incomplete.stderr, /incomplete frontend release/);
  for (const file of outputs) assert.equal(readFileSync(join(build, file), "utf8"), "previous " + file);
  writeFileSync(join(stage, "wasm-build-manifest.json"), "new wasm-build-manifest.json");
  const result = publish();
  assert.equal(result.status, 0, result.stderr);
  for (const file of outputs) assert.equal(readFileSync(join(build, file), "utf8"), "new " + file);
});

test("source bytes and checkout identity must still match at publication", t => {
  const { root, run } = fixture(t);
  for (const dir of ["src", "lib", "bin", ".build"]) mkdirSync(join(root, dir));
  for (const file of ["src/main.cr", "Makefile", "bin/crystal"]) writeFileSync(join(root, file), "1\n");
  const env = { ACTUAL_BOOTSTRAP_SHA256: "bootstrap", LLVM_CONFIG_SHA256: "llvm", GIT_HEAD_SHA: "export-first" };
  const attempt = change => run([
    'SOURCE_TREE_STAMP="$(frontend_source_stamp)"', 'FRONTEND_GIT_HEAD="$(frontend_git_head)"',
    change, 'verify_frontend_sources', 'echo published > .build/published',
  ].join("\n"), env);
  for (const change of ["echo 2 > src/main.cr", "rm src/main.cr", "export GIT_HEAD_SHA=export-second"]) {
    writeFileSync(join(root, "src/main.cr"), "1\n");
    const result = attempt(change);
    assert.notEqual(result.status, 0);
    assert.match(result.stderr, /frontend source generation changed/);
    assert.equal(existsSync(join(root, ".build/published")), false);
  }
  assert.equal(attempt("touch src/main.cr").status, 0);
  assert.equal(readFileSync(join(root, ".build/published"), "utf8"), "published\n");
});
