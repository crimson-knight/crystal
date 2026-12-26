// Count executed heap instructions in a private copy of an M1 timed module.
// Run after prepare.mjs with wasm-tools 1.264.0 and Node 25.2.1. Keep the
// counters out of latency samples. Instantiation and driver I/O are excluded.
import assert from "node:assert/strict";
import {execFileSync} from "node:child_process";
import {readFileSync} from "node:fs";

const path = process.argv[2];
if (!path) throw new Error("Expected a timed render module or handwritten.wasm");
const wat = execFileSync("wasm-tools", ["print", "--name-unnamed", "-"], {
  input: execFileSync("wasm-tools", ["strip", "--all", "-"], {input: readFileSync(path)}), encoding: "utf8"
});
const counters = new Map();
const counted = wat.replace(/^    +((?:struct|array)\.new\w*) (\$\S+).*$/gm,
  (line, opcode, type) => {
    const key = opcode + " " + type;
    if (!counters.has(key)) counters.set(key, "$count" + counters.size);
    const id = counters.get(key);
    return line + `\n    global.get ${id} i32.const 1 i32.add global.set ${id}`;
  });
assert.ok(counters.size, "Missing heap instructions");
const globals = [...counters].map(([key, id]) =>
  `  (global ${id} (export "${key}") (mut i32) (i32.const 0))`).join("\n");
const binary = execFileSync("wasm-tools", ["parse", "-"], {
  input: counted.replace(/^  \(func /m, globals + "\n  (func ")
});

function digest(letter) {
  let page = "<li>" + letter + "</li>";
  for (let depth = 0; depth < 8; depth++) page = "<ul>" + page + page + "</ul>";
  assert.equal(page.length, 4855);
  return Buffer.from(page).reduce((sum, byte, i) => sum + byte * (i + 1), 0);
}

const expected = [digest("A"), digest("B")];
let frame = 0, start, counts;
function snapshot() {
  return Array.from(counters.keys(), key => instance.exports[key].value);
}
function begin() {
  assert.equal(start, undefined);
  start = snapshot();
}
function finish(value) {
  assert.equal(value >>> 0, expected[frame % 2]);
  const current = snapshot().map((count, i) => count - start[i]);
  if (counts) assert.deepEqual(current, counts);
  counts = current;
  start = undefined;
  frame++;
}

const {instance} = await WebAssembly.instantiate(binary, {
  crystal_host: {write: assert.fail, exit: assert.fail}, bench: {begin, finish}
});
if (instance.exports.render) {
  for (let i = 0; i < 2200; i++) {
    begin();
    finish(instance.exports.render(65 + i % 2));
  }
} else {
  instance.exports._start();
}
assert.equal(frame, 2200);
assert.equal(start, undefined);
console.log(JSON.stringify({
  frame, expected, total: counts.reduce((sum, value) => sum + value, 0),
  instructions: Object.fromEntries([...counters.keys()].map((key, i) => [key, counts[i]]))
}, null, 2));
