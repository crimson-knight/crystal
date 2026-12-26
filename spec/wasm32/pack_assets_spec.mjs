// node --test spec/wasm32/pack_assets_spec.mjs
import assert from "node:assert/strict";
import { execFile, spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import { existsSync, mkdtempSync, readFileSync, readdirSync, rmSync, statSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { promisify } from "node:util";
import { test } from "node:test";
import { fileURLToPath, pathToFileURL } from "node:url";
import { loadFrontendAssets } from "../../samples/wasm/frontend/load_assets.mjs";
import { brotliCompressSync, brotliDecompressSync, gunzipSync, gzipSync } from "node:zlib";

const runner = fileURLToPath(new URL("../../samples/wasm/frontend/run_node.mjs", import.meta.url));
const script = fileURLToPath(new URL("../../samples/wasm/frontend/pack_assets.mjs", import.meta.url));
const sha256 = bytes => createHash("sha256").update(bytes).digest("hex");

function fixture(t) {
  const root = mkdtempSync(join(tmpdir(), "frontend-assets-"));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  const wasm = Buffer.from("0061736d01000000", "hex");
  const bundle = Buffer.from('{"files":{"/example.cr":"x = 1"}}');
  writeFileSync(join(root, "compiler.wasm"), wasm);
  writeFileSync(join(root, "source.json"), bundle);
  const args = ["compiler.wasm", sha256(wasm), "source.json", sha256(bundle), "release"];
  function pack() {
    return spawnSync(process.execPath, [script, ...args], { cwd: root, encoding: "utf8" });
  }
  return { root, wasm, bundle, args, pack };
}

test("all encodings serve the pinned pair even beside stale sidecars", t => {
  const { root, wasm, bundle, pack } = fixture(t);
  const stale = Buffer.from("previous release");
  writeFileSync(join(root, "compiler.wasm.br"), brotliCompressSync(stale));
  writeFileSync(join(root, "source.json.gz"), gzipSync(stale));
  const result = pack();
  assert.equal(result.status, 0, result.stderr);
  const path = join(root, "release", result.stdout.trim());
  const manifest = readFileSync(join(path, "manifest.json"));
  assert.equal(sha256(manifest), result.stdout.trim());
  const assets = JSON.parse(manifest);
  for (const [name, original] of [["frontend.wasm", wasm], ["bundle.json", bundle]]) {
    for (const [suffix, decode] of [["", bytes => bytes], [".br", brotliDecompressSync], [".gz", gunzipSync]]) {
      const filename = name + suffix;
      const bytes = readFileSync(join(path, filename));
      assert.deepEqual(assets[filename], { bytes: bytes.length, sha256: sha256(bytes) });
      assert.deepEqual(decode(bytes), original, filename);
    }
  }
  assert.deepEqual(brotliDecompressSync(readFileSync(join(root, "compiler.wasm.br"))), stale);
});

test("reuses an identical release and rejects a damaged one", t => {
  const { root, pack } = fixture(t);
  const first = pack();
  assert.equal(first.status, 0, first.stderr);
  const second = pack();
  assert.equal(second.status, 0, second.stderr);
  assert.equal(second.stdout, first.stdout);
  const id = first.stdout.trim();
  writeFileSync(join(root, "release", id, "frontend.wasm.br"), "damaged");
  const damaged = pack();
  assert.equal(damaged.status, 1);
  assert.match(damaged.stderr, /SHA-256 mismatch/);
  assert.deepEqual(readdirSync(join(root, "release")), [id]);
});

for (const file of ["compiler.wasm", "source.json"]) {
  test("rejects a changed " + file + " before staging either asset", t => {
    const { root, pack } = fixture(t);
    writeFileSync(join(root, file), "changed");
    const result = pack();
    assert.equal(result.status, 1);
    assert.ok(result.stderr.includes("SHA-256 mismatch for " + file), result.stderr);
    assert.ok(!readdirSync(root).includes("release"));
  });
}

// Check the exact failure before looking for artifacts. A script load error
// also exits with status 1 and leaves the output absent.
function rejectBeforeStaging(fixture, args, message) {
  const result = spawnSync(process.execPath, [script, ...args], { cwd: fixture.root, encoding: "utf8" });
  assert.equal(result.status, 1, result.stderr);
  assert.equal(result.stdout, "");
  assert.ok(result.stderr.includes(message), result.stderr);
  assert.equal(existsSync(join(fixture.root, "release")), false);
}

test("requires exactly two path and digest pairs plus an output directory", t => {
  const f = fixture(t);
  const usage = "usage: node pack_assets.mjs WASM WASM_SHA256 BUNDLE BUNDLE_SHA256 OUT";
  for (const args of [[], f.args.slice(0, -1), [...f.args, "extra"], [...f.args.slice(0, -1), ""]]) {
    rejectBeforeStaging(f, args, usage);
  }
});

for (const [index, file] of [[0, "compiler.wasm"], [2, "source.json"]]) {
  test(`rejects an incorrect pin and a missing ${file} independently`, t => {
    const f = fixture(t);
    const args = [...f.args];
    const pin = args[index + 1];
    args[index + 1] = (pin[0] === "0" ? "1" : "0") + pin.slice(1);
    rejectBeforeStaging(f, args, "SHA-256 mismatch for " + file);
    for (const malformed of ["", pin.slice(1), pin + "0", "z" + pin.slice(1)]) {
      args[index + 1] = malformed;
      rejectBeforeStaging(f, args, "SHA-256 mismatch for " + file);
    }
    rmSync(join(f.root, file));
    rejectBeforeStaging(f, f.args, "ENOENT");
  });
}

test("concurrent writers agree and changing the bundle keeps the first release intact", async t => {
  const f = fixture(t);
  const pack = promisify(execFile);
  const jobs = [0, 1].map(() => pack(process.execPath, [script, ...f.args], { cwd: f.root }));
  const [first, second] = await Promise.all(jobs);
  assert.equal(first.stdout, second.stdout);
  const id = first.stdout.trim();
  const out = join(f.root, "release");
  assert.deepEqual(readdirSync(out), [id]);
  const newBytes = Buffer.from('{"files":{"/example.cr":"x = 2"}}');
  writeFileSync(join(f.root, "source.json"), newBytes);
  f.args[3] = sha256(newBytes);
  const updated = f.pack();
  assert.equal(updated.status, 0, updated.stderr);
  const next = updated.stdout.trim();
  assert.notEqual(next, id);
  assert.deepEqual(readFileSync(join(out, id, "bundle.json")), f.bundle);
  assert.deepEqual(readFileSync(join(out, next, "bundle.json")), newBytes);
  assert.deepEqual(readdirSync(out).sort(), [id, next].sort());
});

for (const file of ["manifest.json", "bundle.json.gz"]) {
  test(`preserves the previous release when ${file} is damaged or missing`, t => {
    const { root, pack } = fixture(t);
    const first = pack();
    assert.equal(first.status, 0, first.stderr);
    const id = first.stdout.trim();
    const out = join(root, "release");
    const path = join(out, id, file);
    const previous = readFileSync(path);
    writeFileSync(path, "damaged");
    const damaged = pack();
    assert.equal(damaged.status, 1, damaged.stderr);
    assert.equal(damaged.stdout, "");
    assert.ok(damaged.stderr.includes("SHA-256 mismatch for " + join("release", id, file)), damaged.stderr);
    assert.equal(readFileSync(path, "utf8"), "damaged");
    assert.deepEqual(readdirSync(out), [id]);
    rmSync(path);
    const missing = pack();
    assert.equal(missing.status, 1);
    assert.equal(missing.stdout, "");
    assert.match(missing.stderr, /ENOENT/);
    assert.ok(missing.stderr.includes(file));
    assert.equal(existsSync(path), false);
    assert.deepEqual(readdirSync(out), [id]);
    writeFileSync(path, previous);
    const repaired = pack();
    assert.equal(repaired.status, 0, repaired.stderr);
    assert.equal(repaired.stdout, first.stdout);
    assert.deepEqual(readdirSync(out), [id]);
  });
}

test("published assets are readable by a static server under a private build umask", t => {
  const { root, args } = fixture(t);
  const result = spawnSync(process.execPath, ["--input-type=module", "-e",
    "process.umask(0o077); await import(process.argv[1])", script, ...args], { cwd: root, encoding: "utf8" });
  assert.equal(result.status, 0, result.stderr);
  const release = join(root, "release", result.stdout.trim());
  assert.equal(statSync(join(root, "release")).mode & 0o777, 0o755);
  assert.equal(statSync(release).mode & 0o777, 0o755);
  for (const name of readdirSync(release)) assert.equal(statSync(join(release, name)).mode & 0o777, 0o644, name);
});

test("both readers verify the manifest and the exact raw pair before use", async t => {
  const { root, wasm, bundle, pack } = fixture(t);
  const packed = pack();
  assert.equal(packed.status, 0, packed.stderr);
  const dir = join(root, "release", packed.stdout.trim());
  const urls = ["frontend.wasm", "bundle.json"].map(name => pathToFileURL(join(dir, name)));
  const fromFile = await loadFrontendAssets(...urls, readFileSync);
  assert.deepEqual(fromFile.wasm, wasm);
  assert.deepEqual(fromFile.bundle, JSON.parse(bundle));
  const fromNetwork = await loadFrontendAssets(...urls, async url => new Uint8Array(readFileSync(url)));
  assert.deepEqual(Buffer.from(fromNetwork.wasm), wasm);
  assert.deepEqual(fromNetwork.bundle, fromFile.bundle);

  for (const name of ["manifest.json", "bundle.json", "frontend.wasm"]) {
    const path = join(dir, name);
    const bytes = readFileSync(path);
    const changed = Buffer.from(bytes);
    if (name === "bundle.json") changed[changed.indexOf("1")] = "2".charCodeAt(0);
    else changed[0] ^= 1;
    writeFileSync(path, changed);
    await assert.rejects(loadFrontendAssets(...urls, readFileSync), { message: "SHA-256 mismatch for " + name });
    const command = spawnSync(process.execPath, [runner, ...urls.map(url => fileURLToPath(url)), "--"], { encoding: "utf8" });
    assert.equal(command.status, 1);
    assert.ok(command.stderr.includes("SHA-256 mismatch for " + name), command.stderr);
    rmSync(path);
    await assert.rejects(loadFrontendAssets(...urls, readFileSync), { code: "ENOENT" });
    writeFileSync(path, bytes);
    assert.deepEqual(await loadFrontendAssets(...urls, readFileSync), fromFile);
  }
  writeFileSync(join(dir, "bundle.json"), bundle.subarray(1));
  await assert.rejects(loadFrontendAssets(...urls, readFileSync), { message: "Invalid asset size or pin for bundle.json" });
});

test("loose files remain usable and a release member cannot be mixed with another pair", async t => {
  const { root, wasm, bundle, args, pack } = fixture(t);
  const loose = [pathToFileURL(join(root, args[0])), pathToFileURL(join(root, args[2]))];
  assert.deepEqual(await loadFrontendAssets(...loose, readFileSync), { wasm, bundle: JSON.parse(bundle) });
  const packed = pack();
  assert.equal(packed.status, 0, packed.stderr);
  const release = join(root, "release", packed.stdout.trim());
  const wasmURL = pathToFileURL(join(release, "frontend.wasm"));
  const bundleURL = pathToFileURL(join(release, "bundle.json"));
  const unrelated = pathToFileURL(join(root, "release", "0".repeat(64), "bundle.json"));
  for (const pair of [[wasmURL, unrelated], [wasmURL, loose[1]], [loose[0], bundleURL]]) {
    await assert.rejects(loadFrontendAssets(...pair, () => assert.fail("read before checking release")),
      { message: "Both assets must come from the same release" });
  }
});
