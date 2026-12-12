// node --test spec/wasm32/pack_assets_spec.mjs
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import { mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";
import { brotliCompressSync, brotliDecompressSync, gunzipSync, gzipSync } from "node:zlib";

const script = fileURLToPath(new URL("../../samples/wasm/frontend/pack_assets.mjs", import.meta.url));
const sha256 = bytes => createHash("sha256").update(bytes).digest("hex");

function fixture(t) {
  const root = mkdtempSync(join(tmpdir(), "frontend-assets-"));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  const wasm = Buffer.from("0061736d01000000", "hex");
  const bundle = Buffer.from('{"files":{"/example.cr":"x = 1"}}');
  writeFileSync(join(root, "compiler.wasm"), wasm);
  writeFileSync(join(root, "source.json"), bundle);
  function pack() {
    return spawnSync(process.execPath, [script, "compiler.wasm", sha256(wasm),
      "source.json", sha256(bundle), "release"], { cwd: root, encoding: "utf8" });
  }
  return { root, wasm, bundle, pack };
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
  assert.notEqual(damaged.status, 0);
  assert.match(damaged.stderr, /SHA-256 mismatch/);
  assert.deepEqual(readdirSync(join(root, "release")), [id]);
});

for (const file of ["compiler.wasm", "source.json"]) {
  test("rejects a changed " + file + " before staging either asset", t => {
    const { root, pack } = fixture(t);
    writeFileSync(join(root, file), "changed");
    const result = pack();
    assert.notEqual(result.status, 0);
    assert.match(result.stderr, /SHA-256 mismatch/);
    assert.ok(!readdirSync(root).includes("release"));
  });
}
