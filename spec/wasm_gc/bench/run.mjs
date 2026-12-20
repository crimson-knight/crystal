import {readFileSync, writeFileSync} from "node:fs";
import {recorder} from "./clock.mjs";

const [, , lane, path, profile] = process.argv;
const bytes = readFileSync(path);
if (lane === "wasi") {
  const {WASI} = await import("node:wasi");
  const wasi = new WASI({version: "preview1", args: ["render.wasm"], returnOnExit: true});
  const {instance} = await WebAssembly.instantiate(bytes, wasi.getImportObject());
  process.exitCode = wasi.start(instance);
} else {
  if (!["handwritten", "compiled", "release"].includes(lane))
    throw new Error("expected wasi, handwritten, compiled or release");
  const digests = new Uint32Array(2200);
  const times = new Float64Array(2200);
  let clock;
  const refuse = () => { throw new Error("unexpected render I/O"); };
  const {instance} = await WebAssembly.instantiate(bytes, {
    crystal_host: {write: refuse, exit: refuse},
    bench: {begin: () => clock.begin(), finish: value => clock.finish(value)}
  });
  const {render, _start} = instance.exports;
  function batch() {
    clock = recorder(digests, times);
    if (lane === "handwritten") {
      for (let frame = 0; frame < times.length; ++frame) {
        const label = 65 + frame % 2;
        clock.begin();
        clock.finish(render(label));
      }
    } else {
      _start();
    }
    clock.check();
  }
  batch();
  if (profile) {
    // Profile a separate warm loop. Keep these samples out of runs.csv.
    const {Session} = await import("node:inspector/promises");
    const session = new Session();
    session.connect();
    await session.post("Profiler.enable");
    await session.post("Profiler.setSamplingInterval", {interval: 100});
    await session.post("Profiler.start");
    const expected = digests.slice();
    for (let i = 0; i < 24; ++i) {
      batch();
      if (digests.some((value, index) => value !== expected[index]))
        throw new Error("profile checksum mismatch");
    }
    const result = await session.post("Profiler.stop");
    session.disconnect();
    writeFileSync(profile, JSON.stringify(result.profile));
  }
  for (let i = 0; i < times.length; ++i) console.log(digests[i] + "\n" + times[i]);
}
