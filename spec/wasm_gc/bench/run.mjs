import { readFileSync } from "node:fs";
import { run } from "../host.mjs";

const [, , lane, path] = process.argv;
const bytes = readFileSync(path);
if (lane === "wasi") {
  const { WASI } = await import("node:wasi");
  const wasi = new WASI({version: "preview1", args: ["render.wasm"], returnOnExit: true});
  const { instance } = await WebAssembly.instantiate(bytes, wasi.getImportObject());
  process.exitCode = wasi.start(instance);
} else {
  const digests = new Uint32Array(2200);
  const times = new Float64Array(2200);
  const now = () => Number(process.hrtime.bigint());
  if (lane === "handwritten") {
    const { instance } = await WebAssembly.instantiate(bytes);
    const render = instance.exports.render;
    for (let frame = 0; frame < times.length; ++frame) {
      const start = now();
      const value = render(frame);
      times[frame] = now() - start;
      digests[frame] = value;
    }
  } else if (lane === "compiled") {
    // _start has no clock import. Measure complete newline-delimited records.
    let previous = now(), index = 0;
    const result = run(bytes, (fd, byte) => {
      if (fd === 1 && byte === 10) {
        const end = now();
        times[index++] = end - previous;
        previous = end;
      }
    });
    const lines = new TextDecoder().decode(result.stdout).split("\n");
    if (result.code || result.stderr.length || index !== times.length ||
        lines.pop() !== "" || lines.some(s => !/^\d+$/.test(s) || +s > 0xffffffff))
      throw new Error("invalid compiled render records");
    digests.set(lines.map(Number));
  } else {
    throw new Error("expected wasi, handwritten or compiled");
  }
  for (let i = 0; i < times.length; ++i) console.log(digests[i] + "\n" + times[i]);
}
