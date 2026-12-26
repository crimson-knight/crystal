import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";
import { MemoryFileSystem } from "../../samples/wasm/frontend/crystal_wasi.mjs";

const root = fileURLToPath(new URL("../../", import.meta.url));
const generator = join(root, "samples/wasm/frontend/build_bundle.rb");

function run(...args) {
  return spawnSync("ruby", [generator, ...args], { encoding: "utf8" });
}

function fixture(t) {
  const dir = mkdtempSync(join(tmpdir(), "frontend-bundle-"));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const app = join(dir, "app");
  mkdirSync(app);
  const output = join(dir, "bundle.json");
  function generate(...args) {
    const result = run(output, ...args);
    assert.equal(result.status, 0, result.stderr);
    return JSON.parse(readFileSync(output, "utf8"));
  }
  function refuse(message, ...args) {
    for (const previous of [false, true]) {
      if (previous) writeFileSync(output, "previous");
      else rmSync(output, { force: true });
      const result = run(output, ...args);
      assert.equal(result.status, 1, result.stderr);
      assert.equal(result.stderr, message + "\n");
      if (previous) assert.equal(readFileSync(output, "utf8"), "previous");
      else assert.equal(existsSync(output), false);
    }
  }
  return { app, generate, refuse, output };
}

test("directory mounts publish source, ECR and manifests alongside explicit public assets", t => {
  const { app, generate } = fixture(t);
  mkdirSync(join(app, "views"));
  for (const file of ["app.cr", "views/page.ecr", "shard.yml", "public.json"]) {
    writeFileSync(join(app, file), file);
  }
  for (const file of ["key.pem", "service.json", "prod.yml", ".env", "private.dat", "VERSION", "index.html", "main.js", "style.css"]) {
    writeFileSync(join(app, file), "private");
  }
  for (const dir of ["compiler", "spec", "samples", "examples", "benchmarks", "docs", ".git", ".build", "node_modules", ".amber", ".minecart", "tmp"]) {
    mkdirSync(join(app, dir));
    writeFileSync(join(app, dir, "extra.cr"), dir);
  }
  symlinkSync("key.pem", join(app, "linked.cr"));
  symlinkSync("views", join(app, "linked_dir"));
  const bundle = generate("--crystal-path=/stdlib:/work/lib", "--default-args=--target-profile /config.json",
    "/work=" + app, "/config.json=" + join(app, "public.json"), "/extra=" + join(app, "examples"));
  assert.deepEqual(bundle, {
    dirs: ["/extra", "/work", "/work/views"],
    files: {
      "/work/app.cr": "app.cr",
      "/work/views/page.ecr": "views/page.ecr",
      "/work/shard.yml": "shard.yml",
      "/config.json": "public.json",
      "/extra/extra.cr": "examples",
    },
    crystal_path: "/stdlib:/work/lib",
    default_args: ["--target-profile", "/config.json"],
  });
  const fs = new MemoryFileSystem();
  fs.loadBundle(bundle);
  assert.equal(fs.nodes.has("/work/key.pem"), false);
  assert.equal(new TextDecoder().decode(fs.nodes.get("/config.json").data), "public.json");
});

test("a root mount loads empty wildcard directories and keeps files-only bundles compatible", t => {
  const { app, generate } = fixture(t);
  mkdirSync(join(app, "src", "models"), { recursive: true });
  const bundle = generate("/=" + app);
  assert.deepEqual(bundle, { dirs: ["/", "/src", "/src/models"], files: {} });
  const fs = new MemoryFileSystem();
  assert.equal(fs.nodes.has("/src/models"), false);
  assert.deepEqual(fs.loadBundle(bundle), { files: 0, bytes: 0 });
  const models = fs.nodes.get("/src/models");
  assert.equal(models.type, "dir");
  assert.deepEqual(fs.children("/src/models"), []);
  assert.deepEqual(fs.loadBundle({ files: { "/src/models/one.cr": "π" } }), { files: 1, bytes: 2 });
  assert.equal(fs.nodes.get("/src/models"), models);
  assert.deepEqual(fs.children("/src/models"), ["one.cr"]);
});

test("the stdlib mount includes the syntax highlighter's source and compiler helpers", t => {
  const { generate } = fixture(t);
  const { files } = generate("/stdlib=" + join(root, "src"));
  for (const file of ["crystal/syntax_highlighter.cr", "compiler/crystal/syntax/lexer.cr",
    ...["syntax", "error", "exception", "util", "warnings"].map(name => "compiler/crystal/" + name + ".cr")]) {
    assert.equal(files["/stdlib/" + file], readFileSync(join(root, "src", file), "utf8"));
  }
  assert.equal(files["/stdlib/compiler/crystal/program.cr"], undefined);
  assert.equal(files["/stdlib/compiler/crystal/semantic/main_visitor.cr"], undefined);
});

test("the syntax exception requires a regular prelude and a real compiler tree", t => {
  const { app, generate } = fixture(t);
  mkdirSync(join(app, "compiler", "crystal", "syntax"), { recursive: true });
  writeFileSync(join(app, "compiler", "crystal", "syntax", "extra.cr"), "extra");
  symlinkSync("compiler/crystal/syntax/extra.cr", join(app, "prelude.cr"));
  assert.deepEqual(generate("/=" + app), { dirs: ["/"], files: {} });
  rmSync(join(app, "prelude.cr"));
  assert.deepEqual(generate("/=" + app), { dirs: ["/"], files: {} });
  const other = join(app, "tmp");
  mkdirSync(other);
  writeFileSync(join(other, "prelude.cr"), "");
  symlinkSync("../compiler", join(other, "compiler"));
  assert.deepEqual(generate("/=" + other), { dirs: ["/"], files: { "/prelude.cr": "" } });
});

test("invalid mounts leave the output untouched even after a valid mount", t => {
  const { app, refuse } = fixture(t);
  writeFileSync(join(app, "app.cr"), "1");
  symlinkSync("app.cr", join(app, "link.cr"));
  symlinkSync(".", join(app, "link_dir"));
  for (const mount of ["", "/work=", "/work", "relative=" + app, "/../escape=" + app, "/work/=" + app,
    "//work=" + app, "/work//src=" + app, "/device=/dev/null", "/=" + join(app, "app.cr"), "/file=" + join(app, "link.cr"), "/dir=" + join(app, "link_dir")]) {
    refuse("invalid mount: " + mount, "/valid=" + app, mount);
  }
});

test("a missing source leaves the output untouched", t => {
  const { app, refuse } = fixture(t);
  const missing = join(app, "missing");
  refuse("missing source: " + missing, "/valid=" + app, "/work=" + missing);
});

test("missing output or mounts give the usage line", t => {
  const { refuse } = fixture(t);
  const usage = "usage: build_bundle.rb <out.json> /mount=<directory or file> ...";
  const result = run();
  assert.equal(result.status, 1);
  assert.equal(result.stderr, usage + "\n");
  refuse(usage);
  refuse(usage, "--crystal-path=/stdlib");
});

test("support directories are pruned at project and shard roots while required sources survive", t => {
  const { app, generate, output } = fixture(t);
  const included = [
    "src/docs/page.cr", "src/samples/page.ecr", "src/benchmarks/report.cr", "src/tmp/current.cr",
    "lib/ui/src/examples/page.cr", "lib/ui/src/components/examples/button.cr",
    "lib/ui/lib/colors/src/docs/palette.cr", "lib/ui/components/examples/card.cr",
  ];
  const skipped = ["docs", "examples", "samples", "tmp", "benchmarks", "lib/ui/examples", "lib/ui/docs",
    "lib/ui/lib/colors/samples"];
  for (const name of [...included, ...skipped.map(dir => dir + "/extra.cr")]) {
    const path = join(app, name);
    mkdirSync(join(path, ".."), { recursive: true });
    writeFileSync(path, name);
  }
  const result = run(output, "/work=" + app);
  assert.equal(result.status, 0, result.stderr);
  assert.deepEqual(result.stderr.trim().split("\n").sort(), skipped.map(dir => "skipped directory: /work/" + dir).sort());
  const bundle = JSON.parse(readFileSync(output, "utf8"));
  assert.deepEqual(bundle.files, Object.fromEntries(included.map(file => ["/work/" + file, file])));
  for (const dir of skipped) assert.equal(bundle.dirs.includes("/work/" + dir), false);
  const fromSrc = generate("/work/src=" + join(app, "src"));
  assert.equal(fromSrc.files["/work/src/docs/page.cr"], "src/docs/page.cr");
  const fromShard = generate("/work/lib/ui=" + join(app, "lib/ui"));
  assert.equal(fromShard.files["/work/lib/ui/src/examples/page.cr"], "lib/ui/src/examples/page.cr");
  assert.equal(fromShard.files["/work/lib/ui/examples/extra.cr"], undefined);
});

test("mount conflicts include implicit parent directories in either declaration order", t => {
  const { app, generate, refuse } = fixture(t);
  const source = join(app, "good.cr");
  const directory = join(app, "a.cr");
  mkdirSync(directory);
  writeFileSync(source, "1");
  const file = "/work/a.cr=" + source;
  for (const other of ["/work=" + app, "/work/a.cr=" + directory,
    "/work/a.cr/lib/file.cr=" + source, "/work/a.cr/lib=" + directory]) {
    refuse("mount conflict: /work/a.cr", other, file);
    refuse("mount conflict: /work/a.cr", file, other);
  }
  const merged = generate("/work=" + app, "/work/a.cr=" + directory, "/work/good.cr=" + source);
  assert.deepEqual(merged, { dirs: ["/work", "/work/a.cr"], files: { "/work/good.cr": "1" } });
});

test("invalid UTF-8 names the source and preserves any earlier output", t => {
  const { app, refuse } = fixture(t);
  const source = join(app, "invalid.cr");
  writeFileSync(source, Uint8Array.of(0xff));
  refuse("invalid UTF-8 source: " + source, "/work=" + app);
  refuse("invalid UTF-8 source: " + source, "/work/input=" + source);
});
