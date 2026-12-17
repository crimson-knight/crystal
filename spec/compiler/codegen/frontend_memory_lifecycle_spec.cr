require "weak_ref"
require "../../spec_helper"
require "../../support/gc_tuning_state"

private LIFECYCLE_PROGRAM = <<-CRYSTAL
  struct Pair
    getter left : Int32
    getter right : Int32

    def initialize(@left : Int32, @right : Int32)
    end

    @[NoInline]
    def sum : Int32
      @left + @right
    end
  end

  values = [Pair.new(10, 20), Pair.new(30, 40)]
  puts values.map(&.sum).join(",")
  CRYSTAL

private LIFECYCLE_OUTPUT = "30,70\n"

class FrontendMemoryLifecycleSpecTracker < Crystal::ProgressTracker
  getter collections_in_semantic_release = 0_u64

  def stage(name, *, started_at : Time? = nil, &)
    before = Crystal::GCTuning.collection_number
    result = super(name, started_at: started_at) { yield }
    if name == "Semantic (release)"
      @collections_in_semantic_release = Crystal::GCTuning.collection_number - before
    end
    result
  end
end

class FrontendMemoryReclamationCompiler < Crystal::Compiler
  getter program_ref : WeakRef(Crystal::Program)?
  getter? program_collected_before_object_codegen = false
  getter reclamation_stage : String?

  private def new_program(sources)
    program = super
    @program_ref = WeakRef.new(program)
    program
  end

  private def return_free_memory_to_os : Nil
    @reclamation_stage ||= progress_tracker.current_stage_name
    super
    if ref = @program_ref
      @program_collected_before_object_codegen = ref.value.nil?
    end
  end
end

private def lifecycle_executable_path(directory : String, label : String) : String
  folder = File.join(directory, label)
  Dir.mkdir_p(folder)
  File.join(folder, "program")
end

@[NoInline]
private def make_unreferenced_virtual_location(macro_node : Crystal::Macro) : Crystal::Location
  dead_file = Crystal::VirtualFile.new(macro_node, "dead", nil)
  Crystal::Location.new(dead_file, 1, 1)
end

@[NoInline]
private def scrub_spec_stack(depth : Int32 = 4) : Nil
  {% unless flag?(:gc_none) || flag?(:wasm32) %}
    buffer = uninitialized StaticArray(UInt64, 256)
    ptr = buffer.to_unsafe.as(Void*)
    Intrinsics.memset(ptr, 0_u8, sizeof(typeof(buffer)), true)
    scrub_spec_stack(depth - 1) if depth > 1
    LibGC.is_heap_ptr(ptr)
  {% end %}
end

private def configure_release_compiler(compiler : Crystal::Compiler, *, release_units : Int32 = 4,
                                       release_partition_workers : Int32? = nil,
                                       straight_through : Bool = false,
                                       incremental : Bool = false) : Crystal::Compiler
  compiler.release!
  compiler.release_units = release_units
  compiler.release_partition_workers = release_partition_workers if release_partition_workers
  compiler.release_islands = false
  compiler.n_threads = 8
  compiler.debug = Crystal::Debug::None
  compiler.straight_through = straight_through
  compiler.incremental = incremental
  ENV["CRYSTAL_SPEC_COMPILER_FLAGS"]?.try { |flags| compiler.flags.concat(flags.split) }
  compiler
end

describe "Compiler front-end memory lifecycle" do
  around_each do |example|
    with_gc_tuning_state_restored { example.run }
  end

  describe "#drops_front_end_after_ir_generation?" do
    it "drops Program and AST only when result is discarded, codegen runs, non-incremental, and not sharing build-server heap" do
      compiler = Crystal::Compiler.new
      compiler.drops_front_end_after_ir_generation?(keep_result: false).should be_true
      compiler.drops_front_end_after_ir_generation?(keep_result: true).should be_false

      compiler.no_codegen = true
      compiler.drops_front_end_after_ir_generation?(keep_result: false).should be_false
      compiler.no_codegen = false

      compiler.incremental = true
      compiler.drops_front_end_after_ir_generation?(keep_result: false).should be_false
      compiler.incremental = false

      compiler.infer_reuse_handoff = Crystal::InferReuse::Handoff.new(0, 0, "/tmp/test.sock")
      compiler.drops_front_end_after_ir_generation?(keep_result: false).should be_false
    end
  end

  describe "#returns_semantic_memory_before_codegen?" do
    it "skips the pre-codegen unmap GC when no memory budget is set and runs it when budgeted unless sharing build-server heap" do
      compiler = Crystal::Compiler.new
      compiler.returns_semantic_memory_before_codegen?.should be_false

      compiler.memory_budget = Crystal::MemoryBudget.parse("2G")
      compiler.returns_semantic_memory_before_codegen?.should be_true

      compiler.infer_reuse_handoff = Crystal::InferReuse::Handoff.new(0, 0, "/tmp/test.sock")
      compiler.returns_semantic_memory_before_codegen?.should be_false
    end

    {% unless flag?(:gc_none) || flag?(:wasm32) %}
      it "skips the 3x forced collection in Semantic (release) without a memory budget and runs it with one" do
        with_tempfile("semantic_release_gc_policy") do |directory|
          Dir.mkdir_p(directory)
          program_path = File.join(directory, "program.cr")
          File.write(program_path, "puts 1 + 2\n")
          source = Crystal::Compiler::Source.new(program_path, File.read(program_path))

          unbudgeted_tracker = FrontendMemoryLifecycleSpecTracker.new
          unbudgeted_compiler = Crystal::Compiler.new
          unbudgeted_compiler.progress_tracker = unbudgeted_tracker
          unbudgeted_compiler.debug = Crystal::Debug::None
          unbudgeted_compiler.straight_through = true
          ENV["CRYSTAL_SPEC_COMPILER_FLAGS"]?.try { |flags| unbudgeted_compiler.flags.concat(flags.split) }
          unbudgeted_compiler.build(source, lifecycle_executable_path(directory, "unbudgeted"))
          unbudgeted_tracker.collections_in_semantic_release.should be < 3_u64

          budgeted_tracker = FrontendMemoryLifecycleSpecTracker.new
          budgeted_compiler = Crystal::Compiler.new
          budgeted_compiler.progress_tracker = budgeted_tracker
          budgeted_compiler.memory_budget = Crystal::MemoryBudget.parse("2G")
          budgeted_compiler.debug = Crystal::Debug::None
          budgeted_compiler.straight_through = true
          ENV["CRYSTAL_SPEC_COMPILER_FLAGS"]?.try { |flags| budgeted_compiler.flags.concat(flags.split) }
          budgeted_compiler.build(source, lifecycle_executable_path(directory, "budgeted"))
          budgeted_tracker.collections_in_semantic_release.should be >= 3_u64
        end
      end
    {% end %}
  end

  describe "#build" do
    context "at the boundary of semantic-only compilation" do
      it "retains the program for an empty source when no IR is generated" do
        with_tempfile("check-only") do |output|
          compiler = FrontendMemoryReclamationCompiler.new
          compiler.no_codegen = true
          compiler.prelude = "empty"
          compiler.program?.should be_nil
          compiler.build(Crystal::Compiler::Source.new("empty.cr", ""), output)
          compiler.program?.should_not be_nil
          compiler.reclamation_stage.should be_nil
          File.exists?(output).should be_false
        end
      end
    end

    context "just past the boundary of a valid empty program" do
      it "rejects a stray end before reaching the release stage" do
        with_tempfile("invalid-source") do |output|
          compiler = FrontendMemoryReclamationCompiler.new
          compiler.prelude = "empty"
          expect_raises(Crystal::SyntaxException, "expecting token 'EOF', not 'end'") do
            compiler.build(Crystal::Compiler::Source.new("invalid.cr", "end"), output)
          end
          compiler.reclamation_stage.should be_nil
          File.exists?(output).should be_false
        end
      end
    end

    {% if flag?(:darwin) || (flag?(:linux) && !flag?(:android)) %}
      it "drops @program after IR generation and produces a byte-identical release executable to #compile" do
        with_tempfile("frontend_memory_build_identity") do |directory|
          Dir.mkdir_p(directory)
          program_path = File.join(directory, "program.cr")
          File.write(program_path, LIFECYCLE_PROGRAM)
          source = Crystal::Compiler::Source.new(program_path, File.read(program_path))

          compile_compiler = configure_release_compiler(Crystal::Compiler.new, release_units: 4, straight_through: true)
          compile_exe = lifecycle_executable_path(directory, "compile")
          result = compile_compiler.compile(source, compile_exe)
          compile_compiler.program?.should_not be_nil
          result.program.should eq(compile_compiler.program)

          build_compiler = FrontendMemoryReclamationCompiler.new
          configure_release_compiler(build_compiler, release_units: 4, straight_through: true)
          build_exe = lifecycle_executable_path(directory, "build")
          build_compiler.reclamation_stage.should be_nil
          build_compiler.build(source, build_exe)
          build_compiler.reclamation_stage.should eq("Codegen (crystal)")
          build_compiler.program?.should be_nil
          Crystal::VirtualFile.current_program_files.should be_nil
          {% unless flag?(:gc_none) || flag?(:wasm32) %}
            build_compiler.program_collected_before_object_codegen?.should be_true
          {% end %}

          # Also verify constrained partition workers (workers < parts) with early plan disposal.
          throttled_compiler = configure_release_compiler(Crystal::Compiler.new, release_units: 4, release_partition_workers: 2, straight_through: true)
          throttled_exe = lifecycle_executable_path(directory, "throttled")
          throttled_compiler.build(source, throttled_exe)
          throttled_compiler.program?.should be_nil

          compile_bytes = File.read(compile_exe)
          File.read(build_exe).should eq(compile_bytes)
          File.read(throttled_exe).should eq(compile_bytes)
          Process.capture(build_exe).should eq(LIFECYCLE_OUTPUT)
          Process.capture(throttled_exe).should eq(LIFECYCLE_OUTPUT)
        end
      end

      it "keeps @program in incremental builds so signatures and cache save succeed" do
        with_tempfile("frontend_memory_incremental") do |directory|
          Dir.mkdir_p(directory)
          program_path = File.join(directory, "program.cr")
          File.write(program_path, LIFECYCLE_PROGRAM)
          source = Crystal::Compiler::Source.new(program_path, File.read(program_path))

          compiler = configure_release_compiler(Crystal::Compiler.new, release_units: 2, incremental: true)
          exe = lifecycle_executable_path(directory, "inc")
          compiler.build(source, exe)
          compiler.program?.should_not be_nil
          Process.capture(exe).should eq(LIFECYCLE_OUTPUT)
        end
      end
    {% end %}

    {% unless flag?(:gc_none) || flag?(:wasm32) %}
      it "prunes collected VirtualFile WeakRef shells in Location while preserving live ones" do
        macro_node = Crystal::Macro.new("m", [] of Crystal::Arg, Crystal::Nop.new)
        live_file = Crystal::VirtualFile.new(macro_node, "live", nil)
        live_location = Crystal::Location.new(live_file, 1, 1)
        dead_location = make_unreferenced_virtual_location(macro_node)

        scrub_spec_stack
        3.times { GC.collect }

        pruned = Crystal::Location.prune_dead_virtual_files
        pruned.should be >= 1
        dead_location.filename.should be_nil
        live_location.filename.should eq(live_file)
      end
    {% end %}

    it "severs front-end tables and per-type edges in Program#release_after_codegen" do
      program = Crystal::Program.new
      program.symbols << "sample_symbol"
      macro_node = Crystal::Macro.new("m", [] of Crystal::Arg, Crystal::Nop.new)
      program.virtual_files << Crystal::VirtualFile.new(macro_node, "code", nil)
      program.types?.should_not be_nil
      program.object.subclasses.empty?.should be_false

      program.release_after_codegen

      program.types?.should be_nil
      program.file_modules.empty?.should be_true
      program.unions.empty?.should be_true
      program.virtual_files.empty?.should be_true
      program.symbols.empty?.should be_true
      program.object.subclasses.empty?.should be_true
    end

    it "prints the same cross-compile linker command after dropping @program" do
      with_tempfile("frontend_memory_cross_compile") do |directory|
        Dir.mkdir_p(directory)
        program_path = File.join(directory, "program.cr")
        File.write(program_path, "puts 42\n")
        source = Crystal::Compiler::Source.new(program_path, File.read(program_path))

        compile_out = IO::Memory.new
        c1 = Crystal::Compiler.new
        c1.cross_compile = true
        c1.debug = Crystal::Debug::None
        c1.stdout = compile_out
        ENV["CRYSTAL_SPEC_COMPILER_FLAGS"]?.try { |flags| c1.flags.concat(flags.split) }
        c1.compile(source, File.join(directory, "cross1.o"))

        build_out = IO::Memory.new
        c2 = Crystal::Compiler.new
        c2.cross_compile = true
        c2.debug = Crystal::Debug::None
        c2.stdout = build_out
        ENV["CRYSTAL_SPEC_COMPILER_FLAGS"]?.try { |flags| c2.flags.concat(flags.split) }
        c2.build(source, File.join(directory, "cross2.o"))
        c2.program?.should be_nil

        build_out.to_s.gsub("cross2", "cross").should eq(compile_out.to_s.gsub("cross1", "cross"))
      end
    end
  end
end
