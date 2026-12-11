require "../spec_helper"
require "./spec_helper"
require "../support/gc_tuning_state"

describe "Compiler" do
  around_each do |example|
    with_gc_tuning_state_restored { example.run }
  end

  it "has a valid version" do
    SemanticVersion.parse(Crystal::Config.version)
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

  describe "dsymutil" do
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

    it "follows an explicit setting" do
      compiler = Crystal::Compiler.new
      compiler.dsymutil = true
      compiler.dsymutil?.should be_true

      compiler = Crystal::Compiler.new
      compiler.release!
      compiler.dsymutil = true
      compiler.dsymutil?.should be_true

      compiler = Crystal::Compiler.new
      compiler.release!
      compiler.dsymutil = false
      compiler.dsymutil?.should be_false
    end

    it "writes a .dwarf companion only for native macOS builds with debug info and --dsymutil" do
      compiler = Crystal::Compiler.new
      compiler.release!
      compiler.dsymutil = true
      {% if flag?(:darwin) %}
        compiler.writes_dwarf_companion?.should be_true
      {% else %}
        compiler.writes_dwarf_companion?.should be_false
      {% end %}

      compiler.codegen_target = Crystal::Codegen::Target.new("x86_64-unknown-linux-gnu")
      compiler.dsymutil?.should be_true
      compiler.writes_dwarf_companion?.should be_false

      compiler.codegen_target = Crystal::Codegen::Target.new("wasm32-unknown-wasi")
      compiler.writes_dwarf_companion?.should be_false

      compiler = Crystal::Compiler.new
      compiler.release!
      compiler.dsymutil = true
      compiler.cross_compile = true
      compiler.writes_dwarf_companion?.should be_false

      compiler = Crystal::Compiler.new
      compiler.release!
      compiler.dsymutil = true
      compiler.debug = Crystal::Debug::None
      compiler.writes_dwarf_companion?.should be_false
    end

    it "uses Debug::None for macOS straight-through builds without dsymutil, while keeping DWARF for default release and opt-in combinations" do
      macos_target = Crystal::Codegen::Target.new("aarch64-apple-macosx26.0")
      linux_target = Crystal::Codegen::Target.new("x86_64-unknown-linux-gnu")

      # Default release keeps DWARF debug info exactly as before.
      default_release = Crystal::Compiler.new
      default_release.codegen_target = macos_target
      default_release.release!
      default_release.debug.should eq(Crystal::Debug::Default)

      # macOS --straight-through without --dsymutil drops dead DWARF.
      straight_through = Crystal::Compiler.new
      straight_through.codegen_target = macos_target
      straight_through.release!
      straight_through.straight_through = true
      straight_through.dsymutil?.should be_false
      straight_through.debug.should eq(Crystal::Debug::None)

      # Adding --dsymutil keeps DWARF so dsymutil can link the .dwarf companion.
      straight_through.dsymutil = true
      straight_through.debug.should eq(Crystal::Debug::Default)

      # Explicit --debug is preserved even without --dsymutil.
      explicit_debug = Crystal::Compiler.new
      explicit_debug.codegen_target = macos_target
      explicit_debug.release!
      explicit_debug.straight_through = true
      explicit_debug.debug = Crystal::Debug::All
      explicit_debug.debug.should eq(Crystal::Debug::All)

      # Cross-compile and --emit keep their object/IR output, so DWARF stays.
      cross = Crystal::Compiler.new
      cross.codegen_target = macos_target
      cross.release!
      cross.straight_through = true
      cross.cross_compile = true
      cross.debug.should eq(Crystal::Debug::Default)

      emitted = Crystal::Compiler.new
      emitted.codegen_target = macos_target
      emitted.release!
      emitted.straight_through = true
      emitted.emit_targets = Crystal::Compiler::EmitTarget::Obj
      emitted.debug.should eq(Crystal::Debug::Default)

      # Non-macOS targets embed DWARF directly in the executable (ELF), so DWARF stays.
      linux_straight_through = Crystal::Compiler.new
      linux_straight_through.codegen_target = linux_target
      linux_straight_through.release!
      linux_straight_through.straight_through = true
      linux_straight_through.debug.should eq(Crystal::Debug::Default)
    end

    {% if flag?(:darwin) %}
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
    {% end %}
  end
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
