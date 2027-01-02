import assert from "node:assert/strict";
import {readFileSync} from "node:fs";
import {disassemble, instrument, prepare} from "./prepare.mjs";
import {recorder} from "./clock.mjs";
import {run} from "../host.mjs";

const digests = new Uint32Array(2), times = new Float64Array(2);
const ticks = [0n, 3n, 7n, 1007n, 1018n, 1019n];
const clock = recorder(digests, times, () => ticks.shift());
assert.throws(clock.check, /missing render/);
assert.throws(() => clock.finish(0), /unexpected finish/);
clock.begin();
assert.throws(clock.begin, /unexpected begin/);
assert.throws(clock.check, /missing render/);
clock.finish(0);
assert.deepEqual([...times], [4, 0]);
assert.throws(clock.check, /missing render/);
clock.begin();
clock.finish(-1);
clock.check();
assert.deepEqual([...times], [4, 11]); // Excludes the gap between pages.
assert.deepEqual([...digests], [0, 4294967295]);
assert.throws(clock.begin, /unexpected begin/);
assert.throws(() => clock.finish(0), /unexpected finish/);
clock.check();

const paths = process.argv.slice(2);
assert.equal(paths.length, 2, "expected plain and release modules");
for (const path of paths) {
  const bytes = readFileSync(path);
  const wat = disassemble(bytes);
  const timed = instrument(wat);
  const span = timed.split("call $begin\n")[1].split("call $finish")[0];
  assert.ok(wat.includes(span));
  assert.match(span, /call \$render_page|call \$#func4[\s\S]*i64\.mul[\s\S]*i64\.add/);
  assert.doesNotMatch(span, /i32\.rem_u|call \$write/);
  assert.throws(() => instrument(wat.replace(span, "")), /render entry/);
  assert.throws(() => instrument(wat.replace(span, span + span)), /render entry/);
  assert.throws(() => instrument(wat.replace("i32.rem_u", "i32.add")), /boundaries/);
  assert.throws(() => instrument(wat.replace("i32.const 10\n            local.tee", "i32.const 9\n            local.tee")), /checksum result/);
  assert.throws(() => instrument(wat.replace(/^ +call \$(?:write|#func0)$/gm, "")), /missing checksum writes/);
  const original = run(bytes);
  assert.equal(original.code, 0);
  assert.equal(original.stderr.length, 0);
  const records = [];
  const {instance} = await WebAssembly.instantiate(prepare(bytes), {
    crystal_host: {write: assert.fail, exit: assert.fail},
    bench: {begin() {}, finish(value) { records.push(value >>> 0); }}
  });
  instance.exports._start();
  assert.equal(records.length, 2200);
  assert.equal(records.join("\n") + "\n", new TextDecoder().decode(original.stdout));
  console.log(path, "matched 2200 original checksums and rejected broken clock boundaries");
}
