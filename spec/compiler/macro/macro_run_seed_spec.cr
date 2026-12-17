require "../../spec_helper"
require "file_utils"
require "../../support/env"

# Builds a stand-in standard library (`<root>/src`, one symlink per entry of
# the real one, plus a macro run program) and points `CRYSTAL_PATH` at it.
# Then compiles the program into the cache once and copies that cache entry
# to `<root>/macro_run_seed`, as `scripts/seed_macro_run.cr` does for an
# installed compiler.
private def with_seeded_macro_run(source : String = %(print "seeded tool output"\n), &)
  real_stdlib_dir = File.dirname(Crystal::CrystalPath.new.find("prelude").first)
  with_tempfile("macro_run_seed") do |root|
    stdlib_dir = File.join(root, "src")
    Dir.mkdir_p(stdlib_dir)
    Dir.each_child(real_stdlib_dir) do |entry|
      File.symlink(File.join(real_stdlib_dir, entry), File.join(stdlib_dir, entry))
    end
    tool = File.join(stdlib_dir, "seeded_tool.cr")
    File.write(tool, source)

    with_env("CRYSTAL_PATH": stdlib_dir) do
      compiled = with_env("CRYSTAL_MACRO_RUN_SEED": "write") { new_program.macro_compile(tool) }
      compiled.reused.should be_false

      cache_entry = File.dirname(compiled.filename)
      seed_dir = File.join(root, "macro_run_seed", "seeded_tool.cr")
      Dir.mkdir_p(seed_dir)
      {"macro_run", "recorded_requires", "requires", "compiler", "source_digests"}.each do |file|
        FileUtils.cp(File.join(cache_entry, file), File.join(seed_dir, file))
      end
      FileUtils.rm_rf(cache_entry)

      yield tool, File.join(seed_dir, "macro_run")
    end
  end
end

private def new_program(flags = [] of String)
  compiler = Crystal::Compiler.new
  compiler.flags = flags
  program = Crystal::Program.new
  program.compiler = compiler
  program
end

# Recompute only the outer transport checksum. This allows an isolated
# invalid field to reach the corresponding semantic check.
private def publish_manifest(path : String, manifest : Crystal::Program::MacroCompilation) : Nil
  encoded = manifest.to_json
  File.write(path, encoded)
  seal = Crystal::Program::MacroPublication.new(Crystal::IncrementalCache.content_hash(encoded), manifest.inputs.list_of_requires)
  File.write(File.join(File.dirname(path), "recorded_requires"), seal.to_json)
end

describe "Program#macro_compile with an ordinary cache" do
  it "refuses a missing child manifest after its external macro input changes" do
    with_tempfile("child_manifest") do |directory|
      Dir.mkdir_p(File.join(directory, "tools"))
      tool = File.join(directory, "tools", "outer.cr")
      child = File.join(directory, "tools", "inner.cr")
      message = File.join(directory, "value.txt")
      File.write(message, "one")
      File.write(child, %(print {{ read_file(#{message.inspect}) }}.inspect\n))
      File.write(tool, %(print {{ run("./inner") }}\n))
      first = new_program.macro_compile(tool)
      Process.capture(first.filename).should eq("one")
      new_program.macro_compile(tool).reused.should be_true

      path = File.join(File.dirname(first.filename), "requires")
      manifest = Crystal::Program::MacroCompilation.from_json(File.read(path))
      manifest.inputs.inputs_by_program.size.should eq(1)
      key = manifest.inputs.inputs_by_program.keys.first
      manifest.inputs.source_filenames_by_program.has_key?(key).should be_true
      manifest.inputs.inputs_by_program.delete(key)
      publish_manifest(path, manifest)
      stamp = File.info(message).modification_time
      File.write(message, "two")
      File.utime(stamp, stamp, message)

      repaired = new_program.macro_compile(tool)
      repaired.reused.should be_false
      Process.capture(repaired.filename).should eq("two")
      new_program.macro_compile(tool).reused.should be_true
    end
  end

  it "recompiles after losing only a nested read map before an external edit" do
    with_tempfile("nested_missing") do |directory|
      Dir.mkdir_p(File.join(directory, "tools"))
      tool = File.join(directory, "tools", "emit.cr")
      data = File.join(directory, "value.txt")
      File.write(data, "one")
      File.write(tool, %(print {{ read_file(#{data.inspect}) }}\n))
      initial = new_program.macro_compile(tool)
      Process.capture(initial.filename).should eq("one")
      new_program.macro_compile(tool).reused.should be_true
      path = File.join(File.dirname(initial.filename), "requires")
      original = File.read(path)
      damaged = original.sub(%("macro_read_files":), %("lost_reads":))
      damaged.should_not eq(original)
      File.write(path, damaged)
      stamp = File.info(data).modification_time
      File.write(data, "two")
      File.utime(stamp, stamp, data)
      repaired = new_program.macro_compile(tool)
      repaired.reused.should be_false
      Process.capture(repaired.filename).should eq("two")
      new_program.macro_compile(tool).reused.should be_true
    end
  end

  it "requires the host settings, separate flags and compiler identity on each reuse" do
    with_tempfile("ordinary_manifest") do |directory|
      Dir.mkdir_p(directory)
      tool = File.join(directory, "emit.cr")
      File.write(tool, %(print "current"\n))
      first = new_program.macro_compile(tool)
      first.reused.should be_false
      path = File.join(File.dirname(first.filename), "requires")
      new_program.macro_compile(tool).reused.should be_true

      %w[compiler_identity host_build_identity list_of_flags executable_hash working_directory inputs list_of_sources].each do |field|
        original = File.read(path)
        damaged = original.sub(%("#{field}":), %("missing_#{field}":))
        damaged.should_not eq(original)
        File.write(path, damaged)
        seal_path = File.join(File.dirname(path), "recorded_requires")
        seal = Crystal::Program::MacroPublication.from_json(File.read(seal_path))
        File.write(seal_path, seal.copy_with(manifest_hash: Crystal::IncrementalCache.content_hash(damaged)).to_json)
        repaired = new_program.macro_compile(tool)
        repaired.reused.should be_false
        Process.capture(repaired.filename).should eq("current")
        new_program.macro_compile(tool).reused.should be_true
      end

      manifest = Crystal::Program::MacroCompilation.from_json(File.read(path))
      publish_manifest(path, manifest.copy_with(compiler_identity: "other"))
      new_program.macro_compile(tool).reused.should be_false
      manifest = Crystal::Program::MacroCompilation.from_json(File.read(path))
      publish_manifest(path, manifest.copy_with(host_build_identity: "other"))
      new_program.macro_compile(tool).reused.should be_false
      new_program.macro_compile(tool).reused.should be_true
    end
  end
end

describe "Program#macro_compile with a macro run seed" do
  it "runs the seeded program instead of compiling it into an empty cache" do
    with_seeded_macro_run do |tool, seeded_executable|
      compiled = new_program.macro_compile(tool)

      compiled.reused.should be_true
      compiled.filename.should eq(seeded_executable)
      Process.capture(compiled.filename).should eq("seeded tool output")
    end
  end

  it "compiles the program when a file it was built from has changed" do
    with_seeded_macro_run do |tool, seeded_executable|
      File.touch(tool, Time.utc + 1.hour)
      compiled = new_program.macro_compile(tool)

      compiled.reused.should be_false
      compiled.filename.should_not eq(seeded_executable)
    end
  end

  it "compiles the program when a file it was built from has new content and the same timestamp" do
    with_seeded_macro_run do |tool, seeded_executable|
      modification_time = File.info(tool).modification_time
      File.write(tool, %(print "edited tool output"\n))
      File.touch(tool, modification_time)
      compiled = new_program.macro_compile(tool)

      compiled.reused.should be_false
      Process.capture(compiled.filename).should eq("edited tool output")
    end
  end

  it "compiles the program while a seed is being written" do
    with_seeded_macro_run do |tool, seeded_executable|
      compiled = with_env("CRYSTAL_MACRO_RUN_SEED": "write") { new_program.macro_compile(tool) }

      compiled.reused.should be_false
      compiled.filename.should_not eq(seeded_executable)
    end
  end

  it "writes fresh seed metadata over a warm ordinary cache" do
    with_tempfile("warm_seed") do |directory|
      Dir.mkdir_p(directory)
      tool = File.join(directory, "warm.cr")
      File.write(tool, %(print "warm"\n))
      initial = new_program.macro_compile(tool)
      folder = File.dirname(initial.filename)
      File.exists?(File.join(folder, "compiler")).should be_false
      File.exists?(File.join(folder, "source_digests")).should be_false

      File.touch(tool, Time.utc + 1.hour)
      new_program.macro_compile(tool).reused.should be_true
      compiled = with_env("CRYSTAL_MACRO_RUN_SEED": "write") { new_program.macro_compile(tool) }
      compiled.reused.should be_false
      Process.capture(compiled.filename).should eq("warm")
      File.read(File.join(folder, "compiler")).should_not be_empty
      File.read(File.join(folder, "source_digests")).should contain(tool)
    end
  end

  it "compiles the program when the build defines flags the seed was not built with" do
    with_seeded_macro_run do |tool, seeded_executable|
      compiled = new_program(flags: ["custom"]).macro_compile(tool)

      compiled.reused.should be_false
      compiled.filename.should_not eq(seeded_executable)
    end
  end

  it "compiles the program when another compiler built the seed" do
    with_seeded_macro_run do |tool, seeded_executable|
      File.write(File.join(File.dirname(seeded_executable), "compiler"), "Crystal 0.0.0\n")
      compiled = new_program.macro_compile(tool)

      compiled.reused.should be_false
      compiled.filename.should_not eq(seeded_executable)
    end
  end
end

describe "sealed generator inputs" do
  it "detects loss of an external read independently of the transport checksum" do
    with_tempfile("unwitnessed_input") do |directory|
      Dir.mkdir_p(File.join(directory, "tools"))
      tool = File.join(directory, "tools", "emit.cr")
      message = File.join(directory, "message")
      File.write(message, "old")
      File.write(tool, %(print {{ read_file(#{message.inspect}) }}\n))
      first = new_program.macro_compile(tool)
      Process.capture(first.filename).should eq("old")
      new_program.macro_compile(tool).reused.should be_true
      slot = File.dirname(first.filename)
      manifest = first.manifest
      manifest.inputs.macro_read_files.clear
      manifest.inputs.reason_incomplete.should eq("missing macro read")
      damaged = manifest.to_json
      File.write(File.join(slot, "requires"), damaged)
      seal = Crystal::Program::MacroPublication.new(Crystal::IncrementalCache.content_hash(damaged), manifest.inputs.list_of_requires)
      File.write(File.join(slot, "recorded_requires"), seal.to_json)
      stamp = File.info(message).modification_time
      File.write(message, "new")
      File.utime(stamp, stamp, message)
      second = new_program.macro_compile(tool)
      second.reused.should be_false
      Process.capture(second.filename).should eq("new")
      new_program.macro_compile(tool).reused.should be_true
    end
  end
end

describe "seed execution lifetime" do
  it "keeps a private executable across installation replacement" do
    with_seeded_macro_run do |tool, installed|
      program = new_program
      program.macro_run(tool, [] of String).stdout.should eq("seeded tool output")
      selected = program.compiled_macros_cache[tool]
      selected.reused.should be_true
      selected.filename.should eq(installed)
      selected.execution_filename.should_not eq(installed)
      Crystal::IncrementalCache.hash_file(selected.execution_filename).should eq(selected.manifest.executable_hash)
      File.delete(installed)
      File.write(tool, %(print "replacement"\n))
      program.macro_run(tool, [] of String).stdout.should eq("seeded tool output")
      program.compiled_macros_cache[tool].execution_filename.should eq(selected.execution_filename)
      program.cleanup_files
      File.exists?(selected.execution_filename).should be_false
      program.macro_run(tool, [] of String).stdout.should eq("replacement")
      program.cleanup_files
    end
  end
end

describe "seed directory identity" do
  it "keeps a relative compile-time read anchored to the current build" do
    with_tempdir("seed_origin") do
      File.write("config", "first")
      with_seeded_macro_run(%(print {{ read_file("config") }}\n)) do |tool, installed|
        new_program.macro_compile(tool).filename.should eq(installed)
        Dir.mkdir_p("other")
        File.write("other/config", "second")
        Dir.cd("other") do
          other = new_program.macro_compile(tool)
          other.reused.should be_false
          Process.capture(other.filename).should eq("second")
          new_program.macro_compile(tool).reused.should be_true
        end
        original = new_program.macro_compile(tool)
        Process.capture(original.filename).should eq("first")
      end
    end
  end
end
