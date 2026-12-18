// Invoked by build_wasm_frontend.sh with the verified Node executable.
import { readFileSync, writeFileSync } from "node:fs";
import { brotliCompressSync, brotliDecompressSync, gzipSync, gunzipSync } from "node:zlib";

const paths = process.argv.slice(2);
if (paths.length !== 2) throw new Error("Expected the command and reactor paths");
for (const path of paths) {
  const bytes = readFileSync(path);
  const gzip = gzipSync(bytes, { level: 9 });
  const brotli = brotliCompressSync(bytes);
  if (!gunzipSync(gzip).equals(bytes) || !brotliDecompressSync(brotli).equals(bytes)) {
    throw new Error("Compression round trip failed for " + path);
  }
  writeFileSync(path + ".gz", gzip);
  writeFileSync(path + ".br", brotli);
}
