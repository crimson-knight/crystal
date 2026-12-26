// Observe the actual builder before, at, and after the 65th byte. Add the
// observer only to this test module so measurement size stays reproducible.
import assert from "node:assert/strict";
import {execFileSync} from "node:child_process";
import {readFileSync} from "node:fs";

const source = readFileSync(new URL("handwritten.wat", import.meta.url), "utf8");
const inspect = `
  (func (export "boundary") (result i32 i32 i32 i32 i32 i32 i32 i32)
    (local $b (ref $builder)) (local $at i32) (local $saved i32)
    (local.set $b (struct.new $builder (array.new_default $bytes (i32.const 64)) (i32.const 0)))
    (struct.get $builder $size (local.get $b))
    (loop $fill
      (local.set $saved (call $reserve (local.get $b) (i32.const 1)))
      (array.set $bytes (struct.get $builder $data (local.get $b))
        (local.get $saved) (local.get $saved))
      (br_if $fill (i32.lt_u (local.get $saved) (i32.const 63))))
    (array.len (struct.get $builder $data (local.get $b)))
    (struct.get $builder $size (local.get $b))
    (local.set $at (call $reserve (local.get $b) (i32.const 1)))
    (local.get $at)
    (array.len (struct.get $builder $data (local.get $b)))
    (struct.get $builder $size (local.get $b))
    (array.get_u $bytes (struct.get $builder $data (local.get $b)) (local.get $saved))
    (array.set $bytes (struct.get $builder $data (local.get $b)) (local.get $at) (i32.const 255))
    (array.get_u $bytes (struct.get $builder $data (local.get $b)) (local.get $at))))
`;

function observe(wat) {
  const input = wat.trimEnd().slice(0, -1) + inspect;
  const binary = execFileSync("wasm-tools", ["parse", "-"], {input});
  return new WebAssembly.Instance(new WebAssembly.Module(binary)).exports.boundary();
}
const expected = [0, 64, 64, 64, 128, 65, 63, 255];
assert.deepEqual(observe(source), expected);
const lostLastByte = source.replace("(i32.const 0) (local.get $start))",
  "(i32.const 0) (i32.sub (local.get $start) (i32.const 1)))");
assert.deepEqual(observe(lostLastByte), [0, 64, 64, 64, 128, 65, 0, 255]);
console.log("Byte 65 grew storage to 128. The saved index detected a one-byte short copy.");
