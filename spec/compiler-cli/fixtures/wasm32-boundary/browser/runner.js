// Runs one wasm32-wasi probe module in the browser through the fork's WASI
// shim (samples/wasm/frontend/crystal_wasi.mjs, served next to this file as
// crystal_wasi.js, so every server sends it as JavaScript), the way a web
// page would host a Crystal module:
//
// - files live in the shim's in-memory file system, with /sandbox created;
// - a WASI function the shim does not implement answers ENOSYS (52), so the
//   module still instantiates and the probe sees the error;
// - the `probe_host.add` import is supplied, as a page supplies its own
//   functions to a module.
//
// It writes the module's output, then `exit <code>` or `trap <message>`,
// and the time from fetch to exit, into <pre id="observations">.
import { MemoryFileSystem, WasiHost } from "./crystal_wasi.js";

const ENOSYS = 52;
const observations = document.getElementById("observations");
const parameters = new URLSearchParams(location.search);
const decoder = new TextDecoder();
let printed = "";

async function runProbe() {
  const startedAt = performance.now();
  const response = await fetch(parameters.get("module"));
  const module = await WebAssembly.compile(await response.arrayBuffer());
  const fileSystem = new MemoryFileSystem();
  fileSystem.mkdirs("/sandbox");
  const host = new WasiHost({
    args: ["probe", "first", "second"],
    env: { WASM_HOST: "browser", WASM_SANDBOX: "/sandbox" },
    fs: fileSystem,
    stdout: (bytes) => { printed += decoder.decode(bytes); },
    stderr: (bytes) => { printed += decoder.decode(bytes); },
  });
  host.imports.probe_host = { add: (left, right) => left + right };
  for (const entry of WebAssembly.Module.imports(module)) {
    if (entry.module === "wasi_snapshot_preview1" && !(entry.name in host.imports.wasi_snapshot_preview1)) {
      host.imports.wasi_snapshot_preview1[entry.name] = () => ENOSYS;
    }
  }
  let ending;
  try {
    ending = `exit ${await host.run(module)}`;
  } catch (error) {
    ending = `trap ${error}`;
  }
  return `${printed}\n${ending}\nmilliseconds ${Math.round(performance.now() - startedAt)}\n`;
}

runProbe()
  .catch((error) => `${printed}\nload-error ${error}\n`)
  .then((text) => {
    observations.textContent = text;
    observations.dataset.finished = "true";
  });
