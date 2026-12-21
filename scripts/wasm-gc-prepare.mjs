// Adapt the proof clock to the scalar checksum, after optimization.
import {execFileSync} from "node:child_process";
import {readFileSync, writeFileSync} from "node:fs";
import {pathToFileURL} from "node:url";
import assert from "node:assert/strict";

const [, , proof, input, output] = process.argv;
if (!output) throw new Error("Expected proof spec/wasm_gc directory, input and timed output");
const {disassemble} = await import(pathToFileURL(proof + "/bench/prepare.mjs"));
const {run} = await import(pathToFileURL(proof + "/host.mjs"));

function unique(text, pattern) {
  const matches = [...text.matchAll(pattern)];
  assert.equal(matches.length, 1, String(pattern));
  return matches[0];
}

function instrument(wat) {
  const imports = unique(wat, /^  \(import "crystal_host" "exit" .*$/gm);
  const writes = [...wat.matchAll(/^ +call \$(?:write|#func0)$/gm)];
  assert(writes.length >= 2);
  const driver = wat.slice(0, writes[0].index);
  const output = unique(driver, /^ +i32\.const 10\s+local\.tee \S+\s+array\.new_default/gm);
  // Plain retains the call. Release inlines it and accumulates the result
  // in the local read by the first decimal remainder operation.
  const plain = driver.includes("call $render_page");
  const start = plain ? unique(driver, /^ +call \$render_page$/gm) :
    unique(driver, /^ +i32\.const 8(?=\s+local\.get \S+\s+call \$#func\d+)$/gm);
  const end = plain ? start.index + start[0].length : output.index;
  const digest = unique(driver.slice(output.index), /^ +local\.get (\S+)\s+i32\.const 10\s+i32\.rem_u/gm)[1];
  const span = wat.slice(start.index, end);
  if (!plain) assert.match(span, /array\.get_u[\s\S]+i(?:32|64)\.mul[\s\S]+i(?:32|64)\.add/);
  assert(imports.index < start.index && end <= output.index);
  assert.doesNotMatch(span, /i32\.rem_u|call \$(?:write|exit|#func[01])\b/);
  const clock = `
  (import "bench" "begin" (func $begin))
  (import "bench" "finish" (func $finish (param i32)))`;
  return wat.slice(0, start.index).replace(imports[0], imports[0] + clock) +
    "            call $begin\n" + span + (plain ? "" : "local.get " + digest) +
    "\n            call $finish" + wat.slice(writes[1].index + writes[1][0].length);
}

const bytes = readFileSync(input);
const wat = disassemble(bytes);
const timed = instrument(wat);
for (const damaged of [wat.replace("i32.rem_u", "i32.add"),
    wat.replace(/^ +call \$(?:write|#func0)$/gm, ""),
    wat.replace(/call \$render_page|i32\.const 8\n/g, "")]) {
  assert.throws(() => instrument(damaged));
}
const binary = execFileSync("wasm-tools", ["parse", "-"], {input: timed});
const original = run(bytes);
assert.equal(original.code, 0);
assert.equal(original.stderr.length, 0);
const records = [];
const {instance} = await WebAssembly.instantiate(binary, {
  crystal_host: {write: assert.fail, exit: assert.fail},
  bench: {begin() {}, finish(value) { records.push(value >>> 0); }}
});
instance.exports._start();
assert.equal(records.length, 2200);
assert.equal(records.join("\n") + "\n", new TextDecoder().decode(original.stdout));
writeFileSync(output, binary, {flag: "wx"});
console.log(input, "matched 2200 original checksums and rejected broken clock boundaries");
