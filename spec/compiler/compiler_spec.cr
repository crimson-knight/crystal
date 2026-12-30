require "../spec_helper"
require "./spec_helper"
require "../support/gc_tuning_state"

private def with_straight_through_probe(label : String, & : Crystal::Compiler, Crystal::Compiler::Source, String, String ->) : Nil
  with_tempfile(label, "#{label}.dwarf") do |path, dwarf|
    source_path = "spec/compiler-cli/fixtures/empty-hello-world.cr"
    source = Crystal::Compiler::Source.new(source_path, File.read(source_path))
    compiler = Crystal::Compiler.new
    compiler.prelude = "empty"
    compiler.straight_through = true
    yield compiler, source, path, dwarf
    Process.capture(path).should eq("hello world\n")
  end
end

private def macos_straight_through_compiler : Crystal::Compiler
  compiler = Crystal::Compiler.new
  compiler.release!
  compiler.codegen_target = Crystal::Codegen::Target.new("aarch64-apple-macosx26.0")
  compiler.straight_through = true
  compiler
end

# Exercise the direct linker's completion step without requiring a second
# platform's linker. The initial companion comes from a native build.
class CompanionRelinkCompiler < Crystal::Compiler
  def finish_link(output : String, *, linked : Bool) : Nil
    update_dwarf_companion(output, linked: linked)
  end
end

describe Crystal::TopLevelVisitor::LocationClassRequest do
  describe ".requested?" do
    it "recognizes the direct request" do
      request = Crystal::TopLevelVisitor::LocationClassRequest.new("Location is not a class, it's a struct")
      Crystal::TopLevelVisitor::LocationClassRequest.requested?(request).should be_true
    end

    context "at the boundary with a typed request" do
      it "recognizes the class request inside a require" do
        outer = Crystal::TypeException.new("while requiring an extension")
        outer.inner = Crystal::TopLevelVisitor::LocationClassRequest.new("Location is not a class, it's a struct")
        Crystal::TopLevelVisitor::LocationClassRequest.requested?(outer).should be_true
      end
    end

    context "just past the boundary with an ordinary kind error" do
      it "refuses a missing request and the same message on an unrelated type" do
        outer = Crystal::TypeException.new("while requiring an extension")
        Crystal::TopLevelVisitor::LocationClassRequest.requested?(outer).should be_false
        outer.inner = Crystal::TypeException.new("Location is not a class, it's a struct")
        Crystal::TopLevelVisitor::LocationClassRequest.requested?(outer).should be_false
      end
    end
  end
end

describe "Compiler" do
  around_each do |example|
    with_gc_tuning_state_restored { example.run }
  end

  it "has a valid version" do
    SemanticVersion.parse(Crystal::Config.version)
  end

  it "keeps a syntax class request local to one build on a reused compiler" do
    compiler = Crystal::Compiler.new
    compiler.no_codegen = true
    compiler.flags << "use_mica"
    source = %(require "compiler/crystal/syntax/location"\n)
    extension = "class Crystal::Location; end\n"
    {true, false, true}.each do |extended|
      client = Crystal::Compiler::Source.new("client.cr", extended ? source + extension : source)
      list_of_attempts = [] of Bool
      result = compiler.compile_configure_program(client, "unused") do |program|
        list_of_attempts << program.has_flag?("syntax_location_class")
      end
      list_of_attempts.should eq(extended ? [false, true] : [false])
      result.program.uses_mica_regex_engine?.should be_true
      result.program.crystal.types["Location"].struct?.should eq(!extended)
      compiler.flags.should eq(["use_mica"])
    end

    # A declaration before the require can also request the class.
    early = Crystal::Compiler::Source.new("early.cr", extension + source)
    compiler.top_level_semantic(early).program.crystal.types["Location"].struct?.should be_false
    compiler.flags.should eq(["use_mica"])

    mixed = Crystal::Compiler::Source.new("mixed.cr", source + extension + "struct Crystal::Location; end")
    expect_raises(Crystal::TypeException, "Location is not a struct, it's a class") do
      compiler.compile(mixed, "unused")
    end
    compiler.flags.should eq(["use_mica"])
  end

  it "compiles a file" do
    with_temp_executable "compiler_spec_output" do |path|
      Crystal::Command.run ["build"].concat(program_flags_options).concat([compiler_datapath("compiler_sample"), "-o", path])

      File.exists?(path).should be_true

      Process.capture(path).should eq("Hello!")
    end
  end

  it "runs subcommand in preference to a filename " do
    Dir.cd compiler_datapath do
      with_temp_executable "compiler_spec_output" do |path|
        Crystal::Command.run ["build"].concat(program_flags_options).concat(["compiler_sample", "-o", path])

        File.exists?(path).should be_true

        Process.capture(path).should eq("Hello!")
      end
    end
  end

  describe "#dsymutil?" do
    it "is skipped by default for both unoptimized and optimized builds" do
      compiler = Crystal::Compiler.new
      compiler.dsymutil?.should be_false
      compiler.writes_dwarf_companion?.should be_false

      compiler.debug = Crystal::Debug::All
      compiler.dsymutil?.should be_false
      compiler.writes_dwarf_companion?.should be_false

      Crystal::Compiler::OptimizationMode.each do |mode|
        compiler = Crystal::Compiler.new
        compiler.optimization_mode = mode
        compiler.dsymutil?.should be_false
        compiler.writes_dwarf_companion?.should be_false
      end

      compiler = Crystal::Compiler.new
      compiler.release!
      compiler.dsymutil?.should be_false
      compiler.writes_dwarf_companion?.should be_false
    end

    context "at the boundary" do
      it "accepts an explicit opt-in" do
        compiler = Crystal::Compiler.new
        compiler.release!
        compiler.dsymutil = true
        compiler.dsymutil?.should be_true
      end
    end

    context "just past the boundary" do
      it "honors a later opt-out" do
        compiler = Crystal::Compiler.new
        compiler.release!
        compiler.dsymutil = true
        compiler.dsymutil?.should be_true
        compiler.dsymutil = false
        compiler.dsymutil?.should be_false
      end
    end
  end

  describe "#writes_dwarf_companion?" do
    it "requires opt-in even with debug information" do
      compiler = Crystal::Compiler.new
      compiler.debug = Crystal::Debug::All
      compiler.writes_dwarf_companion?.should be_false
    end

    context "at the boundary" do
      it "requires a macOS host and target with debug info" do
        compiler = Crystal::Compiler.new
        compiler.release!
        compiler.dsymutil = true
        compiler.codegen_target = Crystal::Codegen::Target.new("aarch64-apple-macosx26.0")
        compiler.writes_dwarf_companion?.should eq({{ flag?(:darwin) }})
      end
    end

    context "just past the boundary" do
      it "skips a cross-link, disabled debug or another target independently" do
        compiler = Crystal::Compiler.new
        compiler.release!
        compiler.dsymutil = true
        compiler.cross_compile = true
        compiler.writes_dwarf_companion?.should be_false
        compiler.cross_compile = false
        compiler.debug = Crystal::Debug::None
        compiler.writes_dwarf_companion?.should be_false
        compiler.debug = Crystal::Debug::Default
        compiler.codegen_target = Crystal::Codegen::Target.new("x86_64-unknown-linux-gnu")
        compiler.dsymutil?.should be_true
        compiler.writes_dwarf_companion?.should be_false
        compiler.codegen_target = Crystal::Codegen::Target.new("wasm32-unknown-wasi")
        compiler.writes_dwarf_companion?.should be_false
      end
    end
  end

  describe "#debug" do
    it "defaults to source debug for a release build" do
      compiler = Crystal::Compiler.new
      compiler.release!
      compiler.debug.should eq(Crystal::Debug::Default)
    end

    context "at the boundary" do
      it "keeps default debug for straight-through source branches" do
        compiler = macos_straight_through_compiler
        compiler.debug.should eq(Crystal::Debug::Default)
      end
    end

    context "just past the boundary" do
      it "disables source debug on explicit request" do
        compiler = macos_straight_through_compiler
        compiler.debug = Crystal::Debug::None
        compiler.debug.should_not eq(Crystal::Debug::Default)
        compiler.debug.should eq(Crystal::Debug::None)
      end
    end
  end

  describe "#debug=" do
    it "sets the source and object levels together" do
      compiler = Crystal::Compiler.new
      compiler.debug = Crystal::Debug::All
      compiler.debug.should eq(Crystal::Debug::All)
      compiler.effective_debug.should eq(Crystal::Debug::All)
    end

    context "at the boundary" do
      it "distinguishes explicit default DWARF from disposable DWARF" do
        compiler = macos_straight_through_compiler
        compiler.effective_debug.should eq(Crystal::Debug::None)
        compiler.debug = Crystal::Debug::Default
        compiler.effective_debug.should eq(Crystal::Debug::Default)
        compiler.debug = Crystal::Debug::All
        compiler.effective_debug.should eq(Crystal::Debug::All)
      end
    end

    context "just past the boundary" do
      it "disables emission even after enabling the companion" do
        compiler = macos_straight_through_compiler
        compiler.dsymutil = true
        compiler.debug = Crystal::Debug::None
        compiler.effective_debug.should eq(Crystal::Debug::None)
        compiler.writes_dwarf_companion?.should be_false
      end
    end
  end

  describe "#effective_debug" do
    it "keeps DWARF when straight-through linking requests a companion" do
      compiler = Crystal::Compiler.new
      compiler.straight_through = true
      compiler.dsymutil = true
      compiler.effective_debug.should eq(Crystal::Debug::Default)
    end

    context "at the boundary" do
      it "retains DWARF for ordinary release objects" do
        compiler = Crystal::Compiler.new
        compiler.release!
        compiler.debug.should eq(Crystal::Debug::Default)
        compiler.effective_debug.should eq(Crystal::Debug::Default)
      end
    end

    context "just past the boundary" do
      it "omits only disposable macOS DWARF and restores it for each consumer" do
        compiler = macos_straight_through_compiler
        compiler.dsymutil?.should be_false
        compiler.effective_debug.should eq(Crystal::Debug::None)
        compiler.dsymutil = true
        compiler.effective_debug.should eq(Crystal::Debug::Default)
        compiler.dsymutil = false
        compiler.effective_debug.should eq(Crystal::Debug::None)
        compiler.cross_compile = true
        compiler.effective_debug.should eq(Crystal::Debug::Default)
        compiler.cross_compile = false
        compiler.effective_debug.should eq(Crystal::Debug::None)
        compiler.emit_targets = Crystal::Compiler::EmitTarget::OBJ
        compiler.effective_debug.should eq(Crystal::Debug::Default)
        compiler.emit_targets = Crystal::Compiler::EmitTarget::None
        compiler.effective_debug.should eq(Crystal::Debug::None)
        compiler.codegen_target = Crystal::Codegen::Target.new("x86_64-unknown-linux-gnu")
        compiler.effective_debug.should eq(Crystal::Debug::Default)
      end
    end
  end

  describe "#build" do
    it "runs a straight-through program without a companion by default" do
      with_straight_through_probe("dsym_build_default") do |compiler, source, path, dwarf|
        compiler.build(source, path)
        File.exists?(dwarf).should be_false
      end
    end

    context "at the boundary" do
      it "writes the requested companion on macOS before discarding objects" do
        with_straight_through_probe("dsym_build_optin") do |compiler, source, path, dwarf|
          compiler.dsymutil = true
          compiler.build(source, path)
          File.exists?(dwarf).should eq({{ flag?(:darwin) }})
        end
      end
    end

    context "just past the boundary" do
      it "skips a requested companion when debug is disabled" do
        with_straight_through_probe("dsym_build_disabled") do |compiler, source, path, dwarf|
          compiler.dsymutil = true
          compiler.debug = Crystal::Debug::None
          compiler.build(source, path)
          File.exists?(dwarf).should be_false
        end
      end
    end
  end

  describe "#compile_configure_program" do
    it "runs a straight-through program without a companion by default" do
      with_straight_through_probe("dsym_compile_configure_program_default") do |compiler, source, path, dwarf|
        compiler.compile_configure_program(source, path) do |program|
          program.flags.should contain("debug")
        end
        File.exists?(dwarf).should be_false
      end
    end

    context "at the boundary" do
      it "writes the requested companion on macOS before discarding objects" do
        with_straight_through_probe("dsym_compile_configure_program_optin") do |compiler, source, path, dwarf|
          compiler.dsymutil = true
          compiler.compile_configure_program(source, path) do |program|
            program.flags.should contain("debug")
          end
          File.exists?(dwarf).should eq({{ flag?(:darwin) }})
        end
      end
    end

    context "just past the boundary" do
      it "skips a requested companion when debug is disabled" do
        with_straight_through_probe("dsym_compile_configure_program_disabled") do |compiler, source, path, dwarf|
          compiler.dsymutil = true
          compiler.debug = Crystal::Debug::None
          compiler.compile_configure_program(source, path) do |program|
            program.flags.should_not contain("debug")
          end
          File.exists?(dwarf).should be_false
        end
      end
    end
  end

  {% if flag?(:darwin) %}
    describe "#update_dwarf_companion" do
      it "removes the previous companion when a non-macOS target replaces the executable" do
        with_tempfile("retarget", "retarget.dwarf") do |path, dwarf|
          source_path = "spec/compiler-cli/fixtures/empty-hello-world.cr"
          compiler = CompanionRelinkCompiler.new
          compiler.prelude = "empty"
          compiler.dsymutil = true
          compiler.build(Crystal::Compiler::Source.new(source_path, File.read(source_path)), path)
          File.exists?(dwarf).should be_true
          previous = File.read(dwarf)

          compiler.codegen_target = Crystal::Codegen::Target.new("wasm32-unknown-wasi")
          compiler.writes_dwarf_companion?.should be_false
          compiler.finish_link(path, linked: false)
          File.read(dwarf).should eq(previous)

          compiler.finish_link(path, linked: true)
          File.exists?(dwarf).should be_false
        end
      end

      it "skips the .dwarf file by default in a release build and writes it with --dsymutil" do
        with_tempfile("compiler_spec_dsymutil_release", "compiler_spec_dsymutil_release.dwarf") do |path, dwarf_path|
          Crystal::Command.run ["build", "--release"].concat(program_flags_options).concat([compiler_datapath("compiler_sample"), "-o", path])
          Process.capture(path).should eq("Hello!")
          File.exists?(dwarf_path).should be_false

          Crystal::Command.run ["build", "--release", "--dsymutil"].concat(program_flags_options).concat([compiler_datapath("compiler_sample"), "-o", path])
          Process.capture(path).should eq("Hello!")
          File.exists?(dwarf_path).should be_true
        end
      end

      it "writes the .dwarf file only when asked for in a development build" do
        # The tempfile helper removes both files afterward.
        with_tempfile("compiler_spec_dsymutil", "compiler_spec_dsymutil.dwarf") do |path, dwarf_path|
          Crystal::Command.run ["build"].concat(program_flags_options).concat([compiler_datapath("compiler_sample"), "-o", path])
          Process.capture(path).should eq("Hello!")
          File.exists?(dwarf_path).should be_false

          Crystal::Command.run ["build", "--debug"].concat(program_flags_options).concat([compiler_datapath("compiler_sample"), "-o", path])
          Process.capture(path).should eq("Hello!")
          File.exists?(dwarf_path).should be_false

          Crystal::Command.run ["build", "--dsymutil"].concat(program_flags_options).concat([compiler_datapath("compiler_sample"), "-o", path])
          Process.capture(path).should eq("Hello!")
          File.exists?(dwarf_path).should be_true
        end
      end

      context "at the boundary" do
        it "writes the .dwarf file when asked for after an incremental build that reuses the program" do
          with_tempfile("compiler_spec_dsymutil_incremental", "compiler_spec_dsymutil_incremental.dwarf") do |path, dwarf_path|
            # `Crystal::Command.run` consumes its arguments: give each run a new array.
            build = ["build", "--incremental"].concat(program_flags_options).concat([compiler_datapath("compiler_sample"), "-o", path])
            Crystal::Command.run build.dup
            File.exists?(dwarf_path).should be_false
            executable_time = File.info(path).modification_time

            Crystal::Command.run build.dup.push("--dsymutil")
            File.info(path).modification_time.should eq(executable_time)
            Process.capture(path).should eq("Hello!")
            File.exists?(dwarf_path).should be_true
          end
        end
      end

      context "just past the boundary" do
        it "removes the .dwarf file of the executable a new link replaces" do
          with_tempfile("compiler_spec_dsymutil_relink", "compiler_spec_dsymutil_relink.dwarf") do |path, dwarf_path|
            Crystal::Command.run ["build", "--dsymutil"].concat(program_flags_options).concat([compiler_datapath("compiler_sample"), "-o", path])
            File.exists?(dwarf_path).should be_true

            Crystal::Command.run ["build", "--no-debug"].concat(program_flags_options).concat([compiler_datapath("compiler_sample"), "-o", path])
            Process.capture(path).should eq("Hello!")
            File.exists?(dwarf_path).should be_false

            Crystal::Command.run ["build", "--release", "--dsymutil"].concat(program_flags_options).concat([compiler_datapath("compiler_sample"), "-o", path])
            File.exists?(dwarf_path).should be_true

            Crystal::Command.run ["build", "--release"].concat(program_flags_options).concat([compiler_datapath("compiler_sample"), "-o", path])
            Process.capture(path).should eq("Hello!")
            File.exists?(dwarf_path).should be_false
          end
        end
      end
    end
  {% end %}
end

# The functions a wasm32 build leaves out of asyncify, with and without a collector.
private REMOVELIST_WITH_COLLECTOR = "_start,GC_*,alloc_mark_stack,block_unmap_inner," \
                                    "__funcs_on_exit,__stdio_exit,__uflow,__toread,__fwritex,fwrite,vfprintf"
private REMOVELIST_WITHOUT_COLLECTOR = "_start,__funcs_on_exit,__stdio_exit,__uflow,__toread,__fwritex,fwrite,vfprintf"

# The asyncify flags of a wasm32 build with fibers, for one removelist. The
# removelist is shell-quoted when it needs it (`GC_*` is a glob).
private def asyncify_flags(removelist : String) : String
  "--asyncify #{Process.quote_posix("--pass-arg=asyncify-removelist@#{removelist}")} " \
  "--pass-arg=asyncify-imports@env.crystal_asyncify_switch"
end

describe "Crystal::Compiler.wasm_asyncify_removelist" do
  it "leaves _start, the collector and wasi-libc's exit and stdio out of asyncify" do
    Crystal::Compiler.wasm_asyncify_removelist(links_a_collector: true).should eq(%w[
      _start
      GC_* alloc_mark_stack block_unmap_inner
      __funcs_on_exit __stdio_exit __uflow __toread __fwritex fwrite vfprintf
    ])
  end

  it "names no collector function in a build without one (-Dgc_none)" do
    Crystal::Compiler.wasm_asyncify_removelist(links_a_collector: false).should eq(%w[
      _start
      __funcs_on_exit __stdio_exit __uflow __toread __fwritex fwrite vfprintf
    ])
  end
end

describe "Crystal::Compiler.wasm_optimize_level_options" do
  it "matches each optimization mode to Binaryen's level and shrink settings" do
    {
      Crystal::Compiler::OptimizationMode::O0 => nil,
      Crystal::Compiler::OptimizationMode::O1 => "--optimize-level=1 --shrink-level=0",
      Crystal::Compiler::OptimizationMode::O2 => "--optimize-level=2 --shrink-level=0",
      Crystal::Compiler::OptimizationMode::O3 => "--optimize-level=3 --shrink-level=0",
      Crystal::Compiler::OptimizationMode::Os => "--optimize-level=2 --shrink-level=1",
      Crystal::Compiler::OptimizationMode::Oz => "--optimize-level=2 --shrink-level=2",
    }.each do |mode, options|
      Crystal::Compiler.wasm_optimize_level_options(mode).should eq(options)
    end
  end
end

describe "Crystal::Compiler.wasm_spill_and_asyncify_flags" do
  it "shell-quotes the removelist only when it holds the GC_* glob" do
    Crystal::Compiler.wasm_spill_and_asyncify_flags(skip_fibers: false, needs_pointer_spills: true,
      optimization_mode: Crystal::Compiler::OptimizationMode::O0)
      .to_s.should contain("'--pass-arg=asyncify-removelist@_start,GC_*,")
    Crystal::Compiler.wasm_spill_and_asyncify_flags(skip_fibers: false, needs_pointer_spills: false,
      optimization_mode: Crystal::Compiler::OptimizationMode::O0)
      .to_s.should_not contain("'")
  end

  it "spills pointers before asyncify in a build with fibers and a collector" do
    Crystal::Compiler.wasm_spill_and_asyncify_flags(skip_fibers: false, needs_pointer_spills: true,
      optimization_mode: Crystal::Compiler::OptimizationMode::O0)
      .should eq("--spill-pointers #{asyncify_flags(REMOVELIST_WITH_COLLECTOR)}")
  end

  it "gives asyncify the build's optimization level as a setting, with no pass ahead of the spill" do
    Crystal::Compiler.wasm_spill_and_asyncify_flags(skip_fibers: false, needs_pointer_spills: true,
      optimization_mode: Crystal::Compiler::OptimizationMode::O3)
      .should eq("--spill-pointers --optimize-level=3 --shrink-level=0 #{asyncify_flags(REMOVELIST_WITH_COLLECTOR)}")
  end

  it "spills pointers without fibers, with no level (no asyncify to read it)" do
    Crystal::Compiler.wasm_spill_and_asyncify_flags(skip_fibers: true, needs_pointer_spills: true,
      optimization_mode: Crystal::Compiler::OptimizationMode::O3)
      .should eq("--spill-pointers")
  end

  it "runs only asyncify with -Dgc_none, naming no collector function" do
    Crystal::Compiler.wasm_spill_and_asyncify_flags(skip_fibers: false, needs_pointer_spills: false,
      optimization_mode: Crystal::Compiler::OptimizationMode::Oz)
      .should eq("--optimize-level=2 --shrink-level=2 #{asyncify_flags(REMOVELIST_WITHOUT_COLLECTOR)}")
  end

  it "runs neither without fibers and with -Dgc_none" do
    Crystal::Compiler.wasm_spill_and_asyncify_flags(skip_fibers: true, needs_pointer_spills: false,
      optimization_mode: Crystal::Compiler::OptimizationMode::O3).should be_nil
  end
end

describe "Crystal::Compiler.wasm_name_section_flag" do
  it "keeps the name section through Binaryen with --wasm-names" do
    Crystal::Compiler.wasm_name_section_flag(true).should eq("-g")
  end

  it "adds nothing without --wasm-names" do
    Crystal::Compiler.wasm_name_section_flag(false).should be_nil
  end
end

describe "Crystal::Compiler#wasm_names?" do
  it "is off by default, at every debug level" do
    [Crystal::Debug::None, Crystal::Debug::LineNumbers, Crystal::Debug::Variables, Crystal::Debug::All].each do |debug|
      compiler = Crystal::Compiler.new
      compiler.debug = debug
      compiler.wasm_names?.should be_false
    end
  end
end

describe "Crystal::Compiler target CPU" do
  it "generates code for the target's baseline CPU when no --mcpu is given" do
    {
      "x86_64-unknown-linux-gnu"  => "generic",
      "aarch64-unknown-linux-gnu" => "generic",
      "aarch64-apple-darwin"      => "apple-m1",
      "x86_64-apple-macosx"       => "generic",
    }.each do |triple, baseline|
      compiler = Crystal::Compiler.new
      compiler.codegen_target = Crystal::Codegen::Target.new(triple)
      compiler.effective_mcpu.should eq(baseline)
      compiler.create_target_machine.cpu.should eq(baseline)
    end
  end

  it "treats an empty --mcpu as no --mcpu" do
    compiler = Crystal::Compiler.new
    compiler.codegen_target = Crystal::Codegen::Target.new("x86_64-unknown-linux-gnu")
    compiler.mcpu = ""
    compiler.effective_mcpu.should eq("generic")
  end

  it "generates code for the CPU --mcpu names" do
    compiler = Crystal::Compiler.new
    compiler.codegen_target = Crystal::Codegen::Target.new("x86_64-unknown-linux-gnu")
    compiler.mcpu = "znver4"
    compiler.effective_mcpu.should eq("znver4")
    compiler.create_target_machine.cpu.should eq("znver4")
  end

  it "keys the object cache on the effective CPU, so --mcpu native and the default never share objects" do
    with_temp_executable "compiler_spec_mcpu" do |path|
      source = File.expand_path(compiler_datapath("compiler_sample"))
      flags_file = File.join(Crystal::CacheDir.instance.directory_for(source), "bc_flags#{Crystal::Compiler::OptimizationMode::O0.suffix}")
      baseline = Crystal::Codegen::Target.new(Crystal::Config.host_target.to_s).baseline_cpu

      Crystal::Command.run ["build"].concat(program_flags_options).concat([source, "-o", path])
      File.read(flags_file).should contain("|cpu=#{baseline}|")
      Process.capture(path).should eq("Hello!")

      Crystal::Command.run ["build", "--mcpu", "native"].concat(program_flags_options).concat([source, "-o", path])
      # The features the machine reports go with the name: on a virtual
      # machine that hides some of the CPU model's features, the name alone
      # gives a program that stops at an invalid instruction.
      File.read(flags_file).should contain("|cpu=#{LLVM.host_cpu_name}|#{LLVM.host_cpu_features}|")
      Process.capture(path).should eq("Hello!")

      Crystal::Command.run ["build"].concat(program_flags_options).concat([source, "-o", path])
      File.read(flags_file).should contain("|cpu=#{baseline}|")
    end
  end
end
