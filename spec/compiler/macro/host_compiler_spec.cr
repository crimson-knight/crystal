require "../../spec_helper"

describe "Program#host_compiler" do
  it "runs each generator's own binary even if their paths share a cache directory" do
    with_tempfile("filename_collision") do |directory|
      Dir.mkdir_p(File.join(directory, "a"))
      first = File.join(directory, "a-b.cr")
      second = File.join(directory, "a", "b.cr")
      File.write(first, %(print "A"\n))
      File.write(second, %(print "B"\n))
      program = Crystal::Program.new
      begin
        program.macro_run(first, [] of String).stdout.should eq("A")
        original = program.compiled_macros_cache[first]
        Crystal::IncrementalCache.hash_file(original.execution_filename).should eq(original.manifest.executable_hash)
        program.macro_run(second, [] of String).stdout.should eq("B")
        other = program.compiled_macros_cache[second]
        original.filename.should eq(other.filename)
        original.execution_filename.should_not eq(other.execution_filename)
        Crystal::IncrementalCache.hash_file(other.execution_filename).should eq(other.manifest.executable_hash)
        Crystal::IncrementalCache.hash_file(original.execution_filename).should eq(original.manifest.executable_hash)
        program.macro_run(first, [] of String).stdout.should eq("A")
        program.compiled_macros_cache[first].execution_filename.should eq(original.execution_filename)
      ensure
        program.cleanup_files
      end
    end
  end

  it "reclaims execution links after replacement without invalidating the earlier caller" do
    with_tempfile("generator_lifetime") do |directory|
      Dir.mkdir_p(directory)
      tool = File.join(directory, "tool.cr")
      File.write(tool, %(print "original"\n))
      first = Crystal::Program.new
      first.macro_run(tool, [] of String).stdout.should eq("original")
      previous = first.compiled_macros_cache[tool].execution_filename
      File.exists?(previous).should be_true
      {"one", "two", "three"}.each do |text|
        File.write(tool, %(print #{text.inspect}\n))
        other = Crystal::Program.new
        other.macro_run(tool, [] of String).stdout.should eq(text)
        link = other.compiled_macros_cache[tool].execution_filename
        link.should_not eq(previous)
        File.exists?(link).should be_true
        other.cleanup_files
        File.exists?(link).should be_false
        first.macro_run(tool, [] of String).stdout.should eq("original")
      end
      first.cleanup_files
      File.exists?(previous).should be_false
      first.macro_run(tool, [] of String).stdout.should eq("three")
      first.cleanup_files
      Dir.glob(File.join(File.dirname(previous), "macro_run-*")).should be_empty
    end
  end

  it "keeps each generator bound to its own flags across replacement" do
    with_tempfile("replace_host") do |directory|
      Dir.mkdir_p(directory)
      tool = File.join(directory, "tool.cr")
      File.write(tool, %(print {{ flag?(:custom) }}\n))
      first = Crystal::Program.new
      second = Crystal::Program.new
      begin
        custom = Crystal::Compiler.new
        custom.flags = ["custom"]
        second.compiler = custom
        first.macro_run(tool, [] of String).stdout.should eq("false")
        original = first.compiled_macros_cache[tool].manifest.executable_hash
        second.macro_run(tool, [] of String).stdout.should eq("true")
        second.compiled_macros_cache[tool].manifest.executable_hash.should_not eq(original)
        first.macro_run(tool, [] of String).stdout.should eq("false")
        second.macro_run(tool, [] of String).stdout.should eq("true")
      ensure
        first.cleanup_files
        second.cleanup_files
      end
    end
  end

  it "compiles macro run programs without optimizations, one module per type" do
    program = Crystal::Program.new
    host_compiler = program.host_compiler

    host_compiler.optimization_mode.should eq(Crystal::Compiler::OptimizationMode::O0)
    host_compiler.single_module?.should be_false
  end

  it "keeps macro run programs unoptimized when the program itself is a release build" do
    compiler = Crystal::Compiler.new
    compiler.release!
    program = Crystal::Program.new
    program.compiler = compiler
    host_compiler = program.host_compiler

    host_compiler.optimization_mode.should eq(Crystal::Compiler::OptimizationMode::O0)
    host_compiler.single_module?.should be_false
    host_compiler.n_threads.should eq(compiler.n_threads)
  end

  it "gives macro run programs the release flag, without adding it to the program's compiler" do
    compiler = Crystal::Compiler.new
    compiler.flags = ["custom"]
    program = Crystal::Program.new
    program.compiler = compiler
    host_compiler = program.host_compiler

    host_compiler.flags.should eq(["custom", "release"])
    compiler.flags.should eq(["custom"])
  end

  {false, true}.each do |release|
    it "compiles a macro run program that sees the release flag (#{release ? "release" : "debug"} build)" do
      with_tempfile("macro_run_release_flag_#{release ? "release" : "debug"}") do |directory|
        Dir.mkdir_p(directory)
        File.write(File.join(directory, "print_release_flag.cr"), %(print "macro run release flag: ", {{ flag?(:release) }}\n))
        program = File.join(directory, "program.cr")
        File.write(program, %(puts {{ run("./print_release_flag").stringify }}\n))
        executable = File.join(directory, "program")

        compiler = Crystal::Compiler.new
        compiler.release! if release
        ENV["CRYSTAL_SPEC_COMPILER_FLAGS"]?.try { |flags| compiler.flags.concat(flags.split) }
        result = compiler.compile(Crystal::Compiler::Source.new(program, File.read(program)), executable)

        # The helper was compiled by this build, not reused from the cache.
        result.program.compiled_macros_cache.values.map(&.reused).should eq([false])
        Process.capture(executable).should eq("macro run release flag: true\n")
      end
    end
  end
end

describe Crystal::Program do
  describe "#adopt_after_snapshot" do
    it "recreates the host from the loading compiler and retains the caller's input evidence" do
      program = Crystal::Program.new
      before = program.host_compiler
      before.flags.should eq(["release"])
      inputs = Crystal::MacroProgramInputs.new([] of String)
      program.macro_program_inputs = inputs
      caller = Crystal::Compiler.new
      caller.flags = ["custom"]
      program.compiler = caller
      program.adopt_after_snapshot
      program.macro_program_inputs.should be(inputs)
      after = program.host_compiler
      after.should_not be(before)
      after.should_not be(caller)
      after.flags.should eq(["custom", "release"])
      caller.flags.should eq(["custom"])
      program.host_compiler.should be(after)
    end

    context "at the boundary of a snapshot without a generator" do
      it "creates a distinct host only when requested" do
        program = Crystal::Program.new
        caller = Crystal::Compiler.new
        program.compiler = caller
        program.adopt_after_snapshot
        program.macro_program_inputs.should be_nil
        program.host_compiler.should_not be(caller)
        program.host_compiler.flags.should eq(["release"])
      end
    end

    context "just past the boundary when a cached generator executable is missing" do
      it "drops the stale entry and compiles the tool again" do
        with_tempfile("adopt_host") do |directory|
          Dir.mkdir_p(directory)
          tool = File.join(directory, "tool.cr")
          File.write(tool, %(print "output"\n))
          program = Crystal::Program.new
          program.macro_run(tool, [] of String).stdout.should eq("output")
          entry = program.compiled_macros_cache[tool]
          File.delete(entry.filename)
          program.adopt_after_snapshot
          program.compiled_macros_cache.should be_empty
          program.macro_run(tool, [] of String).stdout.should eq("output")
          program.compiled_macros_cache[tool].reused.should be_false
          File.exists?(entry.filename).should be_true
        end
      end
    end
  end
end

{% if flag?(:unix) %}
  describe "generator publication lifetime" do
    it "reclaims abandoned pins and staging files while preserving live callers" do
      with_tempfile("orphan_generator") do |directory|
        Dir.mkdir_p(directory)
        tool = File.join(directory, "emit.cr")
        File.write(tool, %(print "A"\n))
        caller = Crystal::Program.new
        caller.macro_run(tool, [] of String).stdout.should eq("A")
        active = caller.compiled_macros_cache[tool].execution_filename
        worker = Process.new("true")
        worker.wait.success?.should be_true
        slot = File.dirname(active)
        abandoned = File.join(slot, "macro_run-pin-#{worker.pid}-0123456789abcdef01234567")
        staged = File.join(slot, "macro_run-stage-#{worker.pid}-0123456789abcdef01234567")
        File.link(active, abandoned)
        File.write(staged, "unfinished")
        File.exists?(abandoned).should be_true
        File.exists?(staged).should be_true
        Crystal::Program.new.macro_compile(tool).reused.should be_true
        File.exists?(abandoned).should be_false
        File.exists?(staged).should be_false
        Process.capture(active).should eq("A")
        caller.cleanup_files
        File.exists?(active).should be_false
        caller.cleanup_files
        File.exists?(active).should be_false
      end
    end
  end
{% end %}

describe "#top_level_semantic" do
  it "starts each tooling invocation with its own ordered roots and releases its links" do
    with_tempfile("top_level_tools") do |directory|
      Dir.mkdir_p(directory)
      tool = File.join(directory, "emit.cr")
      File.write(tool, %(print "GENERATED = 1"\n))
      compiler = Crystal::Compiler.new
      compiler.incremental = true
      {"first.cr", "second.cr"}.each do |filename|
        path = File.join(directory, filename)
        source = Crystal::Compiler::Source.new(path, %({{ run("./emit") }}\n))
        result = compiler.top_level_semantic(source)
        compiler.@list_of_source_roots.should eq([path])
        compiler.@list_of_root_hashes.should eq([Crystal::IncrementalCache.content_hash(source.code)])
        run = result.program.compiled_macros_cache[tool]
        File.exists?(run.execution_filename).should be_false
        result.program.tempfiles.should be_empty
      end
    end
  end

  context "at the boundary with an empty source" do
    it "keeps only the empty root digest" do
      compiler = Crystal::Compiler.new
      compiler.incremental = true
      compiler.top_level_semantic(Crystal::Compiler::Source.new("empty.cr", ""))
      compiler.@list_of_root_hashes.should eq([Crystal::IncrementalCache.content_hash("")])
    end
  end

  context "just past the boundary with a failed generator" do
    it "releases the failing invocation and recovers on the next call" do
      with_tempfile("failed_top_level") do |directory|
        Dir.mkdir_p(directory)
        tool = File.join(directory, "emit.cr")
        File.write(tool, "exit 1\n")
        compiler = Crystal::Compiler.new
        compiler.incremental = true
        source = Crystal::Compiler::Source.new(File.join(directory, "main.cr"), %({{ run("./emit") }}\n))
        expect_raises(Crystal::TypeException, /Error executing run \(exit code: 1\)/) { compiler.top_level_semantic(source) }
        slot = Crystal::CacheDir.instance.directory_for(tool)
        Dir.glob(File.join(slot, "macro_run-pin-*")).should be_empty
        compiler.top_level_semantic(Crystal::Compiler::Source.new("next.cr", ""))
        compiler.@list_of_source_roots.should eq(["next.cr"])
      end
    end
  end
end
