// Instrument a private copy after optimization. The original download and
// the compiler's two-import command ABI stay intact. Symbolic references let
// wasm-tools renumber functions when the two clock imports are added.
import {execFileSync} from "node:child_process";
import {readFileSync, writeFileSync} from "node:fs";
import {pathToFileURL} from "node:url";

export function disassemble(bytes) {
  return execFileSync("wasm-tools", ["print", "--name-unnamed", "-"],
    {input: bytes, encoding: "utf8"});
}

function unique(text, pattern, what) {
  const matches = [...text.matchAll(pattern)];
  if (matches.length !== 1) throw new Error("expected one " + what);
  return matches[0];
}

// Match the M1 driver explicitly. A changed compiler must earn a new
// boundary check before its measurements can be compared.
export function instrument(wat) {
  const imports = unique(wat, /^  \(import "crystal_host" "exit" .*$/gm, "exit import");
  const start = unique(wat, /^ +(?:call \$render_page|ref\.null none(?=\s+i32\.const 15\s+i32\.const 8\s+struct\.new \$#type15\s+local\.get \S+\s+call \$#func4))$/gm, "render entry");
  const output = unique(wat, /struct\.get \$#type30 \$#field1\n(?= +local\.set \S+\s+i32\.const 10\s+local\.tee \S+\s+array\.new_default)/g, "checksum result");
  const end = output.index + output[0].length;
  const writes = [...wat.matchAll(/^ +call \$(?:write|#func0)$/gm)];
  if (writes.length < 2) throw new Error("missing checksum writes");
  const stop = writes[1].index + writes[1][0].length;
  const span = wat.slice(start.index, end);
  if (!(imports.index < start.index && start.index < end && end <= writes[0].index &&
        wat.slice(end, stop).includes("i32.rem_u")) ||
      /i32\.rem_u|call \$(?:write|exit|#func[01])\b/.test(span))
    throw new Error("invalid render boundaries");
  const clock = `
  (import "bench" "begin" (func $begin))
  (import "bench" "finish" (func $finish (param i32)))`;
  // The result is still on the operand stack. Consume it directly in
  // finish instead of running the decimal conversion and the two writes.
  return wat.slice(0, start.index).replace(imports[0], imports[0] + clock) +
    "            call $begin\n" + span + "            call $finish" + wat.slice(stop);
}

export function prepare(bytes) {
  return execFileSync("wasm-tools", ["parse", "-"], {input: instrument(disassemble(bytes))});
}

if (import.meta.url === pathToFileURL(process.argv[1]).href) {
  const [, , input, output] = process.argv;
  writeFileSync(output, prepare(readFileSync(input)), {flag: "wx"});
}
