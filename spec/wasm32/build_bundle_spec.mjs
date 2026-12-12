import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";
import { MemoryFileSystem } from "../../samples/wasm/frontend/crystal_wasi.mjs";

const generator = fileURLToPath(new URL("../../samples/wasm/frontend/build_bundle.rb", import.meta.url));

function fixture(t) {
  const root = mkdtempSync(join(tmpdir(), "public-bundle-"));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  const app = join(root, "app");
  mkdirSync(join(app, "views"), { recursive: true });
  const output = join(root, "bundle.json");
  const generate = (...mounts) => spawnSync("ruby", [generator, output, ...mounts], { encoding: "utf8" });
  return { app, output, generate };
}

test("directory mounts publish only Crystal, templates and shard manifests plus explicitly mounted assets", t => {
  const { app, output, generate } = fixture(t);
  for (const file of ["app.cr", "views/page.ecr", "shard.yml", "public.json"]) {
    writeFileSync(join(app, file), file);
  }
  for (const file of ["key.pem", "service.json", "prod.yml", ".env", "private.dat", "VERSION", "index.html", "main.js", "style.css"]) {
    writeFileSync(join(app, file), "confidential");
  }
  symlinkSync("key.pem", join(app, "linked.cr"));
  const result = generate("/work=" + app, "/config.json=" + join(app, "public.json"));
  assert.equal(result.status, 0, result.stderr);
  const bundle = JSON.parse(readFileSync(output, "utf8"));
  assert.deepEqual(bundle.files, {
    "/work/app.cr": "app.cr",
    "/work/views/page.ecr": "views/page.ecr",
    "/work/shard.yml": "shard.yml",
    "/config.json": "public.json",
  });
  const fs = new MemoryFileSystem();
  fs.loadBundle(bundle);
  assert.equal(fs.readFileText("/work/key.pem"), null);
  assert.equal(fs.readFileText("/config.json"), "public.json");
});

test("the syntax support exception stays inside the declared stdlib tree", t => {
  const { app, output, generate } = fixture(t);
  writeFileSync(join(app, "prelude.cr"), "");
  mkdirSync(join(app, "tmp", "crystal", "syntax"), { recursive: true });
  writeFileSync(join(app, "tmp", "crystal", "syntax", "escape.cr"), "confidential");
  symlinkSync("tmp", join(app, "compiler"));
  const result = generate("/=" + app);
  assert.equal(result.status, 0, result.stderr);
  assert.deepEqual(JSON.parse(readFileSync(output, "utf8")).files, { "/prelude.cr": "" });
});

test("a missing source or invalid mount fails before emitting a bundle", t => {
  const { app, generate } = fixture(t);
  for (const mount of ["/work=", "/work", "/work=" + join(app, "missing"), "/../escape=" + app]) {
    const result = generate(mount);
    assert.notEqual(result.status, 0);
    assert.match(result.stderr, /invalid mount|missing source/);
  }
});
