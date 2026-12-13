// node --test spec/wasm32/frontend_reactor_spec.mjs
//
// End-to-end integration and boundary tests exercising the compiled WASI
// reactor (`.build/crystal-frontend-reactor.wasm`) through `WasiHost.instantiateReactor`
// and the one-shot WASI command (`.build/crystal-frontend.wasm`) through `WasiHost.run`.
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";
import { ERRNO, MemoryFileSystem, ProcessExit, WasiHost } from "../../samples/wasm/frontend/crystal_wasi.mjs";

const repoRoot = fileURLToPath(new URL("../..", import.meta.url));
const reactorWasmPath = process.env.CRYSTAL_FRONTEND_REACTOR_WASM
  || join(repoRoot, ".build", "crystal-frontend-reactor.wasm");
const commandWasmPath = process.env.CRYSTAL_FRONTEND_COMMAND_WASM
  || join(repoRoot, ".build", "crystal-frontend.wasm");

const encoder = new TextEncoder();
const decoder = new TextDecoder();

// Use exactly the source selection and guest paths a browser receives.
function generateBundle() {
  const root = mkdtempSync(join(tmpdir(), "frontend-reactor-"));
  try {
    const work = join(root, "work");
    mkdirSync(join(work, "models"), { recursive: true });
    mkdirSync(join(work, "lib"));
    writeFileSync(join(work, "highlighter.cr"), 'require "./models/*"\nrequire "crystal/syntax_highlighter"\nCrystal::SyntaxHighlighter\n');
    const output = join(root, "bundle.json");
    execFileSync("ruby", [
      join(repoRoot, "samples/wasm/frontend/build_bundle.rb"), output,
      "--crystal-path=/stdlib:/work/lib", "--default-args=-Duse_pcre2",
      "/stdlib=" + join(repoRoot, "src"), "/work=" + work,
    ]);
    return JSON.parse(readFileSync(output, "utf8"));
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
}

const bundle = generateBundle();

let cachedReactorModule = null;
function getReactorModule() {
  assert.ok(existsSync(reactorWasmPath), `compiled reactor wasm missing at ${reactorWasmPath}`);
  if (!cachedReactorModule) {
    cachedReactorModule = new WebAssembly.Module(readFileSync(reactorWasmPath));
  }
  return cachedReactorModule;
}

let cachedCommandModule = null;
function getCommandModule() {
  assert.ok(existsSync(commandWasmPath), `compiled command wasm missing at ${commandWasmPath}`);
  if (!cachedCommandModule) {
    cachedCommandModule = new WebAssembly.Module(readFileSync(commandWasmPath));
  }
  return cachedCommandModule;
}

async function createReactorHarness(crystalPath = bundle.crystal_path) {
  const fs = new MemoryFileSystem();
  fs.mkdirs("/cache");
  fs.loadBundle(bundle);

  let stdoutText = "";
  let stderrText = "";
  const host = new WasiHost({
    args: ["crystal-frontend-reactor.wasm"],
    env: {
      CRYSTAL_PATH: crystalPath,
      CRYSTAL_CACHE_DIR: "/cache",
    },
    fs,
    stdout: chunk => { stdoutText += decoder.decode(chunk, { stream: true }); },
    stderr: chunk => { stderrText += decoder.decode(chunk, { stream: true }); },
  });

  const reactor = await host.instantiateReactor(getReactorModule());

  function writeText(path, text) {
    fs.writeFile(path, encoder.encode(text));
  }

  function runCheck(requestPayload) {
    const raw = typeof requestPayload === "string"
      ? requestPayload
      : JSON.stringify(requestPayload);
    writeText("/cache/request.json", raw);
    const exitCode = reactor.check();
    const responseJson = fs.readFileText("/cache/response.json");
    assert.notEqual(responseJson, null, "expected /cache/response.json to be written");
    return { exitCode, response: JSON.parse(responseJson) };
  }

  function resetSession() {
    reactor.instance.exports.crystal_frontend_reset();
  }

  return {
    fs,
    host,
    reactor,
    writeText,
    runCheck,
    resetSession,
    getStdout: () => stdoutText,
    getStderr: () => stderrText,
  };
}

test("the production bundle resolves an empty wildcard and the syntax highlighter in the reactor", async () => {
  assert.equal(bundle.crystal_path, "/stdlib:/work/lib");
  assert.deepEqual(bundle.default_args, ["-Duse_pcre2"]);
  const { fs, runCheck, writeText } = await createReactorHarness();
  assert.equal(fs.nodes.get("/work/models")?.type, "dir");
  assert.deepEqual(fs.children("/work/models"), []);
  assert.ok(fs.readFileText("/stdlib/compiler/crystal/syntax/lexer.cr"));
  assert.equal(fs.readFileText("/stdlib/compiler/crystal/program.cr"), null);
  const request = { entry_filename: "/work/highlighter.cr", list_of_defines: ["use_pcre2"] };
  const cold = runCheck(request);
  assert.equal(cold.exitCode, 0, JSON.stringify(cold.response));
  assert.equal(cold.response.mode, "cold_full");
  assert.equal(runCheck(request).response.mode, "unchanged");
  writeText("/work/models/added.cr", "class Post\nend\n");
  assert.equal(runCheck(request).response.status, "refused");
});

test("force_full replaces a warm reactor program and discards it after a failed check", async () => {
  const { runCheck, writeText } = await createReactorHarness();
  const entry = "/work/forced.cr";
  const request = { entry_filename: entry, prelude: "empty" };
  const forced = { ...request, force_full: true };
  writeText(entry, "1\n");
  assert.equal(runCheck(request).response.mode, "cold_full");
  assert.equal(runCheck(request).response.mode, "unchanged");
  // A fresh generation with identical bytes remains reusable.
  writeText(entry, "1\n");
  assert.equal(runCheck(request).response.mode, "unchanged");
  writeText(entry, "class Replacement\nend\n");
  const refresh = runCheck(forced);
  assert.equal(refresh.exitCode, 0);
  assert.equal(refresh.response.mode, "cold_full");
  assert.equal(runCheck(request).response.mode, "unchanged");
  writeText(entry, ")\n");
  const failed = runCheck(forced);
  assert.equal(failed.exitCode, 1);
  assert.equal(failed.response.mode, "cold_full");
  assert.equal(failed.response.list_of_diagnostics.at(-1).line, 1);
  writeText(entry, "1\n");
  assert.equal(runCheck(request).response.mode, "cold_full");
  assert.equal(runCheck(request).response.mode, "unchanged");
});

test("WASI reactor golden lifecycle: ECR + shards version, unchanged skip, incremental edit, type-error rollback via restoreMemory, VFS subtree rename, and crystal_frontend_reset", async () => {
  const { fs, reactor, writeText, runCheck, resetSession } = await createReactorHarness();

  // Outer /work/shard.yml (0.0.1) vs nearer /work/lib/sample_shard/shard.yml (1.4.2)
  writeText("/work/shard.yml", "name: host_app\nversion: 0.0.1\n");
  writeText("/work/lib/sample_shard/shard.yml", "name: sample_shard\nversion: 1.4.2\n");
  writeText(
    "/work/lib/sample_shard/src/sample_shard/version.cr",
    "module SampleShard\n  {% begin %}\n    VERSION = {{ `shards version #{__DIR__}`.strip.stringify }}\n  {% end %}\nend\n",
  );
  writeText("/work/views/home/index.ecr", "<h1><%= SampleShard::VERSION %>: <%= count %></h1>\n");

  const makeController = bodyExpr => [
    'require "ecr"',
    'require "sample_shard/version"',
    '{% raise "wrong version #{SampleShard::VERSION}" unless SampleShard::VERSION == "1.4.2" %}',
    "",
    "class HomeController",
    "  def count : Int32",
    `    ${bodyExpr}`,
    "  end",
    "",
    "  def render_home : String",
    '    ECR.render("/work/views/home/index.ecr")',
    "  end",
    "end",
    "",
    "HomeController.new.render_home",
    "",
  ].join("\n");

  writeText("/work/app.cr", makeController("1"));
  const request = {
    entry_filename: "/work/app.cr",
    prelude: "prelude",
    list_of_defines: ["use_pcre2"],
  };

  // 1. Cold full check with ECR + `shards version`
  const cold = runCheck(request);
  assert.equal(cold.exitCode, 0, JSON.stringify(cold.response));
  assert.equal(cold.response.status, "ok");
  assert.equal(cold.response.mode, "cold_full");
  assert.equal(cold.response.warnings_count, 0);

  const cleanCheckpoint = reactor.snapshotMemory();

  // 2. Unchanged skip
  const unchanged = runCheck(request);
  assert.equal(unchanged.exitCode, 0);
  assert.equal(unchanged.response.mode, "unchanged");
  assert.equal(unchanged.response.retyped_defs_count, 0);

  // 3. Valid incremental method-body edit
  writeText("/work/app.cr", makeController("42"));
  const edited = runCheck(request);
  assert.equal(edited.exitCode, 0);
  assert.equal(edited.response.status, "ok");
  assert.equal(edited.response.mode, "incremental_retype");
  assert.equal(edited.response.retyped_defs_count, 1);

  // 4. Incremental type error -> restore clean linear-memory checkpoint -> fast incremental recovery
  writeText("/work/app.cr", makeController('"not_an_int"'));
  const typeErr = runCheck(request);
  assert.equal(typeErr.exitCode, 1);
  assert.equal(typeErr.response.status, "error");
  assert.equal(typeErr.response.mode, "incremental_retype");
  const leafDiag = typeErr.response.list_of_diagnostics.at(-1);
  assert.ok(leafDiag);
  assert.equal(leafDiag.file, "/work/app.cr");
  assert.equal(leafDiag.line, 6);
  assert.match(leafDiag.message, /must return Int32/);

  reactor.restoreMemory(cleanCheckpoint);
  writeText("/work/app.cr", makeController("99"));
  const recovered = runCheck(request);
  assert.equal(recovered.exitCode, 0, JSON.stringify(recovered.response));
  assert.equal(recovered.response.status, "ok");
  assert.equal(recovered.response.mode, "incremental_retype");

  // 5. VFS directory subtree rename (`/work/views` -> `/work/templates`) leaves no orphaned `/work/views/home/index.ecr`
  // and forces reuse refusal when checked against the retained program.
  assert.equal(fs.renameNode("/work/views", "/work/templates"), ERRNO.SUCCESS);
  const afterRename = runCheck(request);
  assert.equal(afterRename.exitCode, 2);
  assert.equal(afterRename.response.status, "refused");

  // Restore `/work/views` and prove `crystal_frontend_reset` forces `cold_full`.
  assert.equal(fs.renameNode("/work/templates", "/work/views"), ERRNO.SUCCESS);
  const rewarmed = runCheck(request);
  assert.equal(rewarmed.exitCode, 0);
  assert.equal(rewarmed.response.mode, "cold_full");

  resetSession();
  const afterExplicitReset = runCheck(request);
  assert.equal(afterExplicitReset.exitCode, 0);
  assert.equal(afterExplicitReset.response.mode, "cold_full");
});

test("WASI reactor breaking input boundaries: malformed JSON, empty entry, memory_limit_bytes edges, OOM exit 3, malformed ECR, and required-file cold MAX_AST_DEPTH", async () => {
  const { fs, writeText, runCheck, resetSession } = await createReactorHarness();

  // 1. Malformed request JSON -> structured reactor_fault response (exit 1), never an unhandled WASI trap.
  const brokenJson = runCheck("{");
  assert.equal(brokenJson.exitCode, 1);
  assert.equal(brokenJson.response.status, "error");
  assert.equal(brokenJson.response.mode, "reactor_fault");
  assert.ok(brokenJson.response.list_of_diagnostics.length > 0);

  // 2. Empty entry_filename -> exact error diagnostic.
  const emptyEntry = runCheck({ entry_filename: "", prelude: "empty" });
  assert.equal(emptyEntry.exitCode, 1);
  assert.equal(emptyEntry.response.status, "error");
  assert.equal(emptyEntry.response.list_of_diagnostics[0].message, "entry_filename is required");

  // 3. memory_limit_bytes boundaries: -1 (below), 4294967296 (4 GiB above), 4294967295 (largest valid), 0 (smallest valid / reset).
  writeText("/work/tiny.cr", "1\n");

  const belowLimit = runCheck({ entry_filename: "/work/tiny.cr", prelude: "empty", memory_limit_bytes: -1 });
  assert.equal(belowLimit.exitCode, 1);
  assert.equal(
    belowLimit.response.list_of_diagnostics[0].message,
    "memory_limit_bytes must be between 0 and 4294967295, got -1",
  );

  const aboveLimit = runCheck({ entry_filename: "/work/tiny.cr", prelude: "empty", memory_limit_bytes: 4294967296 });
  assert.equal(aboveLimit.exitCode, 1);
  assert.equal(
    aboveLimit.response.list_of_diagnostics[0].message,
    "memory_limit_bytes must be between 0 and 4294967295, got 4294967296",
  );

  const maxLimit = runCheck({ entry_filename: "/work/tiny.cr", prelude: "empty", memory_limit_bytes: 4294967295 });
  assert.equal(maxLimit.exitCode, 0);
  assert.equal(maxLimit.response.status, "ok");

  const zeroReset = runCheck({ entry_filename: "/work/tiny.cr", prelude: "empty", memory_limit_bytes: 0 });
  assert.equal(zeroReset.exitCode, 0);
  assert.equal(zeroReset.response.status, "ok");

  // 4. Smallest positive memory cap (`--memory-limit 1`) on WASI command module exits with code 3 and exact OOM message.
  {
    const oomFs = new MemoryFileSystem();
    oomFs.mkdirs("/cache");
    oomFs.mkdirs("/stdlib");
    oomFs.writeFile("/work/tiny.cr", encoder.encode("1\n"));
    let oomStderr = "";
    const oomHost = new WasiHost({
      args: ["crystal-frontend.wasm", "--prelude=empty", "--memory-limit", "1", "/work/tiny.cr"],
      env: { CRYSTAL_PATH: "/stdlib", CRYSTAL_CACHE_DIR: "/cache" },
      fs: oomFs,
      stdout: () => {},
      stderr: chunk => { oomStderr += decoder.decode(chunk, { stream: true }); },
    });
    const oomCode = await oomHost.run(getCommandModule());
    assert.equal(oomCode, 3);
    assert.match(oomStderr, /Error: out of memory: the type check needs more than the memory limit \(--memory-limit\)/);
  }

  // 5. Malformed ECR (`<h1><%=`) inside WASI reactor returns structured error and recovers on next check.
  resetSession();
  writeText("/work/bad_view.ecr", "<h1><%=");
  writeText(
    "/work/ecr_entry.cr",
    'require "ecr"\nclass ViewBox\n  def render : String\n    ECR.render("/work/bad_view.ecr")\n  end\nend\nViewBox.new.render\n',
  );
  const badEcr = runCheck({
    entry_filename: "/work/ecr_entry.cr",
    prelude: "prelude",
    list_of_defines: ["use_pcre2"],
  });
  assert.equal(badEcr.exitCode, 1);
  assert.equal(badEcr.response.status, "error");
  const ecrMessage = badEcr.response.list_of_diagnostics.map(d => d.message).join("\n");
  assert.match(ecrMessage, /Syntax error in \/work\/bad_view\.ecr:1:8/);
  assert.match(ecrMessage, /Unexpected end of file inside <%=/);

  writeText("/work/bad_view.ecr", "<h1>Fixed</h1>\n");
  const fixedEcr = runCheck({
    entry_filename: "/work/ecr_entry.cr",
    prelude: "prelude",
    list_of_defines: ["use_pcre2"],
  });
  assert.equal(fixedEcr.exitCode, 0, JSON.stringify(fixedEcr.response));
  assert.equal(fixedEcr.response.status, "ok");

  // 6. Cold-check MAX_AST_DEPTH boundary (128 accepted, 129 refused) in a required file.
  resetSession();
  writeText("/work/depth_entry.cr", 'require "./depth_required"\n');
  writeText("/work/depth_required.cr", `${Array(128).fill("true").join(" && ")}\n`);
  const depthAtEdge = runCheck({ entry_filename: "/work/depth_entry.cr", prelude: "empty" });
  assert.equal(depthAtEdge.exitCode, 0, JSON.stringify(depthAtEdge.response));

  resetSession();
  writeText("/work/depth_required.cr", `${Array(129).fill("true").join(" && ")}\n`);
  const depthOverEdge = runCheck({ entry_filename: "/work/depth_entry.cr", prelude: "empty" });
  assert.equal(depthOverEdge.exitCode, 1);
  const leafDepthDiag = depthOverEdge.response.list_of_diagnostics.at(-1);
  assert.ok(leafDepthDiag);
  assert.equal(leafDepthDiag.file, "/work/depth_required.cr");
  assert.match(leafDepthDiag.message, /syntax nesting too deep \(exceeds 128\)/);
});

test("WASI reactor sustains 1,000 consecutive incremental edits with flat WebAssembly linear memory", async () => {
  const { host, writeText, runCheck } = await createReactorHarness();

  writeText("/work/loop_entry.cr", 'require "./loop_controller"\nLoopController.new.step\n');
  writeText("/work/loop_controller.cr", "class LoopController\n  def step : Int32\n    0\n  end\nend\n");

  const req = { entry_filename: "/work/loop_entry.cr", prelude: "empty" };
  const cold = runCheck(req);
  assert.equal(cold.exitCode, 0);
  assert.equal(cold.response.mode, "cold_full");

  let bytesAt100 = 0;
  for (let i = 1; i <= 1000; i++) {
    writeText("/work/loop_controller.cr", `class LoopController\n  def step : Int32\n    ${i}\n  end\nend\n`);
    const res = runCheck(req);
    assert.equal(res.exitCode, 0);
    assert.equal(res.response.mode, "incremental_retype");
    assert.equal(res.response.retyped_defs_count, 1);
    if (i === 100) {
      bytesAt100 = host.memory.buffer.byteLength;
    }
  }

  const bytesAt1000 = host.memory.buffer.byteLength;
  console.log("WASI memory at edits 100 and 1000 (bytes)", bytesAt100, bytesAt1000);
  // Linear memory across 900 sustained re-types must stay flat (at most 16 MiB drift).
  assert.ok(
    bytesAt1000 <= bytesAt100 + 16 * 1024 * 1024,
    `expected flat linear memory across 1,000 edits (at 100: ${bytesAt100}, at 1000: ${bytesAt1000})`,
  );
});

test("relative directory fallback yields to a new sibling .cr in its parent", async () => {
  const { fs, writeText, runCheck } = await createReactorHarness();
  const request = { entry_filename: "/app/main.cr", prelude: "empty" };
  writeText("/app/main.cr", 'require "../shared"\nVALUE\n');
  writeText("/shared/shared.cr", "VALUE = 1\n");
  assert.equal(runCheck(request).exitCode, 0);
  assert.equal(runCheck(request).response.mode, "unchanged");
  const child = fs.nodes.get("/shared").mtimeNs;
  writeText("/shared.cr", ")\n");
  assert.equal(fs.nodes.get("/shared").mtimeNs, child);
  const warm = runCheck(request);
  const cold = runCheck({ ...request, force_full: true });
  assert.equal(cold.exitCode, 1);
  assert.equal(cold.response.list_of_diagnostics.at(-1).file, "/shared.cr");
  assert.equal(warm.exitCode, 2);
  assert.match(warm.response.refusal_reason, /require "\.\.\/shared" resolves to different files/);
  assert.ok(fs.deleteNode("/shared.cr"));
  assert.equal(runCheck(request).exitCode, 0);
  assert.equal(runCheck(request).response.mode, "unchanged");
});

test("input buffer ownership keeps generation-based checks consistent with cold parsing", async () => {
  const { fs, runCheck } = await createReactorHarness();
  const request = { entry_filename: "/work/owned.cr", prelude: "empty" };
  for (const raw of [false, true]) {
    const bytes = encoder.encode("1\n");
    const node = fs.writeFile(request.entry_filename, raw ? bytes.buffer : bytes);
    const stamp = node.mtimeNs;
    assert.equal(runCheck({ ...request, force_full: true }).exitCode, 0);
    bytes[0] = 41; // ')'
    assert.equal(node.mtimeNs, stamp);
    assert.equal(runCheck(request).response.mode, "unchanged");
    assert.equal(runCheck({ ...request, force_full: true }).exitCode, 0);
    fs.writeFile(request.entry_filename, bytes);
    assert.ok(node.mtimeNs > stamp);
    assert.equal(runCheck(request).exitCode, 1);
  }
});

for (const change of ["removed", "shadowed"]) {
  test("ECR helper lookup is checked when the helper is " + change, async () => {
    const { fs, runCheck, writeText } = await createReactorHarness("/work/lib:/stdlib");
    const request = { entry_filename: "/work/view.cr", list_of_defines: ["use_pcre2"] };
    writeText(request.entry_filename, 'require "ecr"\nECR.render("/work/view.ecr")\n');
    writeText("/work/view.ecr", "hello\n");
    const helper = "/stdlib/ecr/process.cr";
    const shadow = "/work/lib/ecr/process.cr";
    const original = fs.readFileBytes(helper);
    assert.ok(original);
    const initial = runCheck(request);
    assert.equal(initial.exitCode, 0, JSON.stringify(initial.response));
    assert.equal(runCheck(request).response.mode, "unchanged");
    if (change === "removed") assert.ok(fs.deleteNode(helper));
    else writeText(shadow, "# different helper\n");
    const warm = runCheck(request);
    const cold = runCheck({ ...request, force_full: true });
    assert.equal(cold.exitCode, 1, JSON.stringify(cold.response));
    assert.match(cold.response.list_of_diagnostics.map(d => d.message).join("\n"),
      change === "removed" ? /can't find.*ecr\/process/ : /run.*not supported/);
    assert.equal(warm.exitCode, 2);
    assert.match(warm.response.refusal_reason, /ecr\/process/);
    if (change === "removed") fs.writeFile(helper, original);
    else assert.ok(fs.deleteNode(shadow));
    assert.equal(runCheck(request).exitCode, 0);
    assert.equal(runCheck(request).response.mode, "unchanged");
  });
}

test("a retained heap cap blocks growth until zero or an omitted field resets it", async () => {
  const cap = 32 * 1024 * 1024;
  const request = { entry_filename: "/work/cap.cr", prelude: "empty" };
  const large = "#" + "a".repeat(cap + 1) + "\n1\n";
  for (const reset of [{ memory_limit_bytes: cap }, { memory_limit_bytes: 0 }, {}]) {
    const { host, writeText, runCheck, getStderr } = await createReactorHarness();
    writeText(request.entry_filename, "1\n");
    assert.equal(runCheck(request).response.mode, "cold_full");
    assert.equal(runCheck({ ...request, memory_limit_bytes: cap }).response.mode, "unchanged");
    assert.ok(host.memory.buffer.byteLength < cap);
    writeText(request.entry_filename, large);
    const grow = () => runCheck({ ...request, ...reset, force_full: true });
    if (reset.memory_limit_bytes === cap) {
      assert.throws(grow, error => error instanceof ProcessExit && error.code === 3);
      assert.match(getStderr(), /out of memory: the type check needs more than the memory limit/);
    } else {
      const result = grow();
      assert.equal(result.exitCode, 0, JSON.stringify(result.response));
      assert.ok(host.memory.buffer.byteLength > cap);
      assert.equal(runCheck(request).response.mode, "unchanged");
    }
  }
});

test("an empty wildcard and a missing wildcard directory require different results", async () => {
  const { fs, runCheck, writeText } = await createReactorHarness();
  const request = { entry_filename: "/work/wildcard.cr", prelude: "empty" };
  for (const wildcard of ["*", "**"]) {
    writeText(request.entry_filename, 'require "./models/' + wildcard + '"\n');
    const forced = { ...request, force_full: true };
    assert.equal(runCheck(forced).exitCode, 0);
    assert.equal(runCheck(request).response.mode, "unchanged");
    assert.ok(fs.deleteNode("/work/models"));
    const warm = runCheck(request);
    const cold = runCheck(forced);
    assert.equal(cold.exitCode, 1);
    assert.match(cold.response.list_of_diagnostics.at(-1).message, /can't find file.*models/);
    assert.equal(warm.exitCode, 2);
    assert.match(warm.response.refusal_reason, /models/);
    fs.mkdirs("/work/models");
    const restored = runCheck(request);
    assert.equal(restored.exitCode, 0);
    assert.equal(restored.response.mode, "cold_full");
    assert.equal(runCheck(forced).exitCode, restored.exitCode);
    assert.equal(runCheck(request).response.mode, "unchanged");
  }
});

test("a previous heap cap is cleared before reading the next JSON request", async () => {
  const cap = 32 * 1024 * 1024;
  const request = { entry_filename: "/work/input.cr", prelude: "empty" };
  for (const reset of [{ memory_limit_bytes: 0 }, {}]) {
    const { host, writeText, runCheck } = await createReactorHarness();
    writeText(request.entry_filename, "1\n");
    assert.equal(runCheck(request).response.mode, "cold_full");
    assert.equal(runCheck({ ...request, memory_limit_bytes: cap }).response.mode, "unchanged");
    assert.ok(host.memory.buffer.byteLength < cap);
    // Trailing JSON whitespace forces the allocation in the file adapter.
    const large = JSON.stringify({ ...request, ...reset }) + " ".repeat(cap + 1);
    const result = runCheck(large);
    assert.equal(result.exitCode, 0, JSON.stringify(result.response));
    assert.equal(result.response.mode, "unchanged");
    assert.ok(host.memory.buffer.byteLength > cap);
    assert.equal(runCheck(request).response.mode, "unchanged");
  }
});

test("the reactor distinguishes Int64 input overflow from a representable invalid heap cap", async () => {
  const { runCheck, writeText } = await createReactorHarness();
  const request = { entry_filename: "/work/limits.cr", prelude: "empty" };
  writeText(request.entry_filename, "1\n");
  for (const value of ["9223372036854775807", "-9223372036854775808"]) {
    const result = runCheck('{"memory_limit_bytes":' + value + '}');
    assert.equal(result.exitCode, 1);
    assert.equal(result.response.list_of_diagnostics[0].message,
      "memory_limit_bytes must be between 0 and 4294967295, got " + value);
  }
  for (const value of ["9223372036854775808", "-9223372036854775809", '""', '"text"']) {
    const result = runCheck('{"memory_limit_bytes":' + value + '}');
    assert.equal(result.exitCode, 1);
    assert.equal(result.response.mode, "reactor_fault");
    const message = result.response.list_of_diagnostics[0].message;
    assert.match(message, /JSON::.*(memory_limit_bytes|Int64|integer|number)/is);
    assert.equal(runCheck(request).exitCode, 0);
  }
});

test("changing identities, deleting inputs and restoring a small project keep reactor storage bounded", async () => {
  const { fs, host, reactor, writeText, runCheck, resetSession } = await createReactorHarness();
  const entry = "/work/churn.cr";
  const request = { entry_filename: entry, prelude: "empty" };
  const program = n => [
    "def left : Symbol", "  :left", "end",
    "def right : Symbol", "  :right", "end",
    "def value : Symbol", "  local_" + n + " = :state_" + n,
    "  " + (n % 2 ? "left" : "right"), "  local_" + n, "end", "value", "",
  ].join("\n");
  let baseline;
  for (let i = 1; i <= 1000; i++) {
    writeText(entry, program(i));
    const result = runCheck(request);
    assert.equal(result.exitCode, 0, JSON.stringify(result.response));
    assert.equal(runCheck(request).response.mode, "unchanged");
    if (i % 50 === 0) {
      assert.ok(fs.deleteNode(entry));
      const missing = runCheck(request);
      assert.equal(missing.exitCode, 1);
      assert.match(missing.response.list_of_diagnostics[0].message, /does not exist/);
      writeText(entry, program(i));
      assert.equal(runCheck(request).response.mode, "cold_full");
    }
    assert.ok(host.memory.buffer.byteLength < 64 * 1024 * 1024, "unbounded guest heap at edit " + i);
    if (i === 100) baseline = host.memory.buffer.byteLength;
  }
  const final = host.memory.buffer.byteLength;
  console.log("WASI mixed churn at edits 100 and 1000 (bytes)", baseline, final);
  assert.ok(final <= baseline + 16 * 1024 * 1024);
  assert.equal(host.fds.size, 4);
  const large = "a".repeat(4 * 1024 * 1024);
  assert.equal(runCheck('{"entry_filename":"' + large).response.mode, "reactor_fault");
  assert.equal(runCheck({ ...request, padding: large }).response.mode, "cold_full");
  assert.equal(runCheck(request).response.mode, "unchanged");
  assert.ok(fs.nodes.get("/cache/request.json").data.byteLength < 1024);
  assert.ok(fs.nodes.get("/cache/response.json").data.byteLength < 1024);
  const snapshot = reactor.snapshotMemory();
  host.memory.grow(1);
  writeText(entry, ")\n");
  assert.equal(runCheck(request).exitCode, 1);
  reactor.restoreMemory(snapshot);
  writeText(entry, program(1000));
  assert.equal(runCheck(request).response.mode, "unchanged");
  resetSession();
  assert.equal(runCheck(request).response.mode, "cold_full");
  assert.equal(host.fds.size, 4);
});

test("unsupported explicit and profile targets report errors and permit recovery", async () => {
  const { writeText, runCheck } = await createReactorHarness();
  const entry = "/work/target.cr";
  const request = { entry_filename: entry, prelude: "empty" };
  const target = "riscv64-unknown-linux-gnu";
  writeText(entry, "1\n");
  writeText("/work/profile.json", JSON.stringify({ target }));
  for (const invalid of [{ target }, { target_profile_path: "/work/profile.json" }]) {
    const reply = runCheck({ ...request, ...invalid, force_full: true });
    assert.equal(reply.exitCode, 1);
    assert.equal(reply.response.status, "error");
    assert.match(reply.response.list_of_diagnostics.at(-1).message, /unsupported target architecture: riscv64/);
    assert.equal(runCheck(request).response.mode, "cold_full");
    assert.equal(runCheck(request).response.mode, "unchanged");
  }
});


test("the raw reactor yields before replacement and resumes on the same live input", async () => {
  const { fs, reactor, writeText } = await createReactorHarness();
  const api = reactor.instance.exports;
  const initial = reactor.snapshotMemory();
  const entry = "/work/rotate.cr";
  const request = JSON.stringify({ entry_filename: entry, prelude: "empty" });
  writeText("/cache/request.json", request);
  const set = body => writeText(entry, "def value : Int32\n  " + body + "\nend\nvalue\n");
  set("1");
  assert.equal(api.crystal_frontend_try_warm(), 3n);
  assert.equal(fs.readFileText("/cache/response.json"), null);
  reactor.restoreMemory(initial);
  assert.equal(api.crystal_frontend_check(), 0);
  set("2");
  assert.equal(api.crystal_frontend_try_warm(), 0n);
  assert.equal(JSON.parse(fs.readFileText("/cache/response.json")).retyped_defs_count, 1);
  set("local = 3; local");
  const pending = api.crystal_frontend_try_warm();
  assert.equal(pending, 5n);
  reactor.restoreMemory(initial);
  assert.equal(api.crystal_frontend_confirm(Number(pending - 4n)), 0);
  const confirmed = JSON.parse(fs.readFileText("/cache/response.json"));
  assert.equal(confirmed.retyped_defs_count, 1);
  assert.equal(confirmed.mode, "incremental_retype");
  assert.equal(reactor.check(), 0);
  assert.equal(JSON.parse(fs.readFileText("/cache/response.json")).mode, "unchanged");
  set("false");
  assert.equal(reactor.check(), 1);
  assert.match(JSON.parse(fs.readFileText("/cache/response.json")).list_of_diagnostics.at(-1).message, /must return Int32/);
});

test("the managed host keeps warm heap identity and replaces it on the exact cold boundary", async () => {
  const { host, reactor, runCheck, writeText } = await createReactorHarness();
  const entry = "/work/heap-owner.cr";
  const request = { entry_filename: entry, prelude: "empty" };
  const source = n => "def number : Int32\n  " + n + "\nend\nnumber\n";
  writeText(entry, source(0));
  assert.equal(runCheck(request).response.mode, "cold_full");
  const first = reactor.instance;
  const oldMemory = first.exports.memory;
  for (let i = 1; i <= 63; i++) {
    writeText(entry, source(i));
    assert.equal(runCheck(request).response.mode, "incremental_retype");
    assert.equal(reactor.instance, first);
    assert.equal(host.memory, oldMemory);
  }
  const checkpoint = reactor.snapshotMemory();
  oldMemory.grow(64);
  writeText(entry, source(64));
  const replaced = runCheck(request);
  assert.equal(replaced.exitCode, 0);
  assert.equal(replaced.response.retyped_defs_count, 1);
  assert.notEqual(reactor.instance, first);
  assert.notEqual(host.memory, oldMemory);
  assert.equal(host.memory, reactor.instance.exports.memory);
  assert.ok(host.memory.buffer.byteLength < oldMemory.buffer.byteLength);
  const second = reactor.instance;
  writeText(entry, source(65));
  assert.equal(runCheck(request).response.mode, "incremental_retype");
  assert.equal(reactor.instance, second);
  reactor.restoreMemory(checkpoint);
  assert.equal(reactor.instance, first);
  assert.equal(host.memory, oldMemory);
  writeText(entry, source("false"));
  assert.equal(runCheck(request).exitCode, 1);
  assert.notEqual(reactor.instance, first);
  writeText(entry, source(66));
  assert.equal(runCheck(request).response.mode, "cold_full");
});

test("malformed UTF-8 in an entry and dependency produces file-specific diagnostics and cold recovery", async () => {
  const { fs, writeText, runCheck } = await createReactorHarness();
  const entry = "/work/encoding.cr", dep = "/work/bytes.cr";
  const request = { entry_filename: entry, prelude: "empty" };
  const valid = 'require "./bytes"\n';
  for (const path of [entry, dep]) {
    writeText(entry, valid);
    writeText(dep, "1\n");
    for (const force_full of [true, false]) {
      fs.writeFile(path, Uint8Array.of(0xff));
      const result = runCheck({ ...request, force_full });
      assert.equal(result.exitCode, 1);
      const error = result.response.list_of_diagnostics.at(-1);
      assert.equal(error.file, path);
      assert.equal(error.message, "malformed UTF-8 source");
      writeText(path, path === entry ? valid : "1\n");
      assert.equal(runCheck(request).response.mode, "cold_full");
      assert.equal(runCheck(request).response.mode, "unchanged");
    }
  }
});

test("forced full checks of identical source replace each heap and keep the same capacity", async () => {
  const { host, writeText, runCheck } = await createReactorHarness();
  const request = { entry_filename: "/work/identical.cr", prelude: "empty", force_full: true };
  writeText(request.entry_filename, "1\n");
  let baseline;
  for (let i = 0; i < 100; i++) {
    const previous = host.memory;
    const result = runCheck(request);
    assert.equal(result.exitCode, 0);
    assert.equal(result.response.mode, "cold_full");
    assert.notEqual(host.memory, previous);
    baseline ??= host.memory.buffer.byteLength;
    assert.equal(host.memory.buffer.byteLength, baseline);
  }
});
