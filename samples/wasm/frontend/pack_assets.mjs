// Stage an immutable pair for a static host. Supply the approved raw SHA-256
// digests from the compiler and bundle builds. Serve only OUT/<printed digest>/
// with Content-Encoding negotiation and Vary: Accept-Encoding on the raw URLs.
// Example: node pack_assets.mjs app.wasm "$WASM_SHA" app.json "$BUNDLE_SHA" out
import { createHash } from "node:crypto";
import { chmodSync, mkdirSync, mkdtempSync, readFileSync, renameSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { brotliCompressSync, brotliDecompressSync, gzipSync, gunzipSync } from "node:zlib";

const [wasmPath, wasmHash, bundlePath, bundleHash, output] = process.argv.slice(2);
if (process.argv.length !== 7 || !output) {
  throw new Error("usage: node pack_assets.mjs WASM WASM_SHA256 BUNDLE BUNDLE_SHA256 OUT");
}

const sha256 = bytes => createHash("sha256").update(bytes).digest("hex");

function pinned(path, digest) {
  const bytes = readFileSync(path);
  if (sha256(bytes) !== digest) throw new Error("SHA-256 mismatch for " + path);
  return bytes;
}

// Read once so a concurrent rebuild cannot change the verified inputs.
// Existing compressed siblings can belong to an older compiler generation.
const wasm = pinned(wasmPath, wasmHash);
const bundle = pinned(bundlePath, bundleHash);
// A caller can supply an existing server root with its own access policy.
if (mkdirSync(output, { recursive: true })) chmodSync(output, 0o755);
const stage = mkdtempSync(join(output, ".staging-"));
const assets = {};

function store(filename, bytes) {
  writeFileSync(join(stage, filename), bytes);
  assets[filename] = { bytes: bytes.length, sha256: sha256(bytes) };
}

function encode(name, raw) {
  store(name, raw);
  for (const [suffix, compress, decode] of [
    [".br", brotliCompressSync, brotliDecompressSync],
    [".gz", bytes => gzipSync(bytes, { level: 9 }), gunzipSync],
  ]) {
    const encoded = compress(raw);
    if (!decode(encoded).equals(raw)) throw new Error("Round trip failed for " + name + suffix);
    store(name + suffix, encoded);
  }
}

try {
  encode("frontend.wasm", wasm);
  encode("bundle.json", bundle);
  const manifest = JSON.stringify(assets, null, 2) + "\n";
  const digest = sha256(manifest);
  writeFileSync(join(stage, "manifest.json"), manifest);
  // Publish read-only assets for other users even under a restrictive umask.
  for (const name of [...Object.keys(assets), "manifest.json"]) chmodSync(join(stage, name), 0o644);
  chmodSync(stage, 0o755);
  const release = join(output, digest);
  try {
    renameSync(stage, release);
  } catch (error) {
    // A repeated or concurrent build can already have staged this exact pair.
    if (error.code !== "ENOTEMPTY" && error.code !== "EEXIST") throw error;
    pinned(join(release, "manifest.json"), digest);
    for (const [file, info] of Object.entries(assets)) pinned(join(release, file), info.sha256);
  }
  console.log(digest);
} finally {
  rmSync(stage, { recursive: true, force: true });
}
