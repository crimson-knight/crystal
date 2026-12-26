// A packed release uses the approved manifest digest as its directory name.
// Read exactly the bytes that will be compiled and mounted, after any HTTP
// Content-Encoding has been decoded. Loose development files have no pin.
const releaseId = url => url.pathname.split("/").at(-2);
const isDigest = value => /^[a-f0-9]{64}$/.test(value);

async function verify(bytes, digest, name) {
  const actual = new Uint8Array(await crypto.subtle.digest("SHA-256", bytes));
  const hex = Array.from(actual, byte => byte.toString(16).padStart(2, "0")).join("");
  if (hex !== digest) throw new Error("SHA-256 mismatch for " + name);
}

export async function loadFrontendAssets(wasmURL, bundleURL, read) {
  const decoder = new TextDecoder("utf-8", { fatal: true });
  let manifest;
  const id = releaseId(wasmURL);
  if (isDigest(id) || isDigest(releaseId(bundleURL))) {
    const directory = new URL(".", wasmURL);
    if (!isDigest(id) || directory.href !== new URL(".", bundleURL).href) {
      throw new Error("Both assets must come from the same release");
    }
    const bytes = await read(new URL("manifest.json", directory));
    await verify(bytes, id, "manifest.json");
    manifest = JSON.parse(decoder.decode(bytes));
    if (!manifest) throw new Error("Invalid frontend manifest");
  }

  async function load(url, name) {
    const bytes = await read(url);
    if (manifest) {
      const pin = manifest[name];
      if (!isDigest(pin?.sha256) || pin.bytes !== bytes.length) throw new Error("Invalid asset size or pin for " + name);
      await verify(bytes, pin.sha256, name);
    }
    return bytes;
  }

  const [wasm, json] = await Promise.all([load(wasmURL, "frontend.wasm"), load(bundleURL, "bundle.json")]);
  return { wasm, bundle: JSON.parse(decoder.decode(json)) };
}
