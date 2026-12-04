require "../spec_helper"
require "./spec_helper"

describe "Compiler" do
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
    it "is skipped for unoptimized builds and runs for optimized builds" do
      compiler = Crystal::Compiler.new
      compiler.dsymutil?.should be_false

      compiler.optimization_mode = Crystal::Compiler::OptimizationMode::O2
      compiler.dsymutil?.should be_true

      compiler = Crystal::Compiler.new
      compiler.release!
      compiler.dsymutil?.should be_true
    end

    it "follows an explicit setting" do
      compiler = Crystal::Compiler.new
      compiler.dsymutil = true
      compiler.dsymutil?.should be_true

      compiler = Crystal::Compiler.new
      compiler.release!
      compiler.dsymutil = false
      compiler.dsymutil?.should be_false
    end

    {% if flag?(:darwin) %}
      it "writes the .dwarf file only when asked for in a development build" do
        # The tempfile helper removes both files afterward.
        with_tempfile("compiler_spec_dsymutil", "compiler_spec_dsymutil.dwarf") do |path, dwarf_path|
          Crystal::Command.run ["build"].concat(program_flags_options).concat([compiler_datapath("compiler_sample"), "-o", path])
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
        end
      end
    {% end %}
  end
end

# The asyncify flags of a wasm32 build with fibers; `_start` and the C
# runtime's collector, exit and stdio functions stay uninstrumented.
private ASYNCIFY_FLAGS = "--asyncify " \
                         "--pass-arg=asyncify-removelist@_start,GC_*,alloc_mark_stack,block_unmap_inner," \
                         "__funcs_on_exit,__stdio_exit,__uflow,__toread,__fwritex,fwrite,vfprintf " \
                         "--pass-arg=asyncify-imports@env.crystal_asyncify_switch"

describe "Crystal::Compiler.wasm_spill_and_asyncify_flags" do
  it "spills pointers before asyncify in a build with fibers and a collector" do
    Crystal::Compiler.wasm_spill_and_asyncify_flags(skip_fibers: false, needs_pointer_spills: true)
      .should eq("--spill-pointers #{ASYNCIFY_FLAGS}")
  end

  it "spills pointers without fibers" do
    Crystal::Compiler.wasm_spill_and_asyncify_flags(skip_fibers: true, needs_pointer_spills: true)
      .should eq("--spill-pointers")
  end

  it "runs only asyncify with -Dgc_none" do
    Crystal::Compiler.wasm_spill_and_asyncify_flags(skip_fibers: false, needs_pointer_spills: false)
      .should eq(ASYNCIFY_FLAGS)
  end

  it "runs neither without fibers and with -Dgc_none" do
    Crystal::Compiler.wasm_spill_and_asyncify_flags(skip_fibers: true, needs_pointer_spills: false).should be_nil
  end

  it "optimizes at the build's level before both passes, so asyncify optimizes its instrumentation" do
    Crystal::Compiler.wasm_spill_and_asyncify_flags(skip_fibers: false, needs_pointer_spills: true,
      optimization_mode: Crystal::Compiler::OptimizationMode::O3)
      .should eq("-O3 --spill-pointers #{ASYNCIFY_FLAGS}")
    Crystal::Compiler.wasm_spill_and_asyncify_flags(skip_fibers: true, needs_pointer_spills: true,
      optimization_mode: Crystal::Compiler::OptimizationMode::Os)
      .should eq("-Os --spill-pointers")
  end

  it "adds no optimization level when neither pass runs" do
    Crystal::Compiler.wasm_spill_and_asyncify_flags(skip_fibers: true, needs_pointer_spills: false,
      optimization_mode: Crystal::Compiler::OptimizationMode::O3).should be_nil
  end

  it "leaves the collector and the C runtime's indirect callers out of asyncify" do
    Crystal::Compiler::WASM_ASYNCIFY_REMOVELIST.should contain("_start")
    Crystal::Compiler::WASM_ASYNCIFY_REMOVELIST.should contain("GC_*")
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
      File.read(flags_file).should contain("|cpu=#{LLVM.host_cpu_name}|")
      Process.capture(path).should eq("Hello!")

      Crystal::Command.run ["build"].concat(program_flags_options).concat([source, "-o", path])
      File.read(flags_file).should contain("|cpu=#{baseline}|")
    end
  end
end
