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

# The least share of each sample that a released build has collected before
# object code generation. The samples hold only this build's own definitions, so
# earlier examples in the same process cannot change the count.
private MINIMUM_COLLECTED_PERCENT = 75_u8

# How many builds `build_until_released` makes at most. One stale word can keep
# part of a released front end reachable: 1 of 72 runs of this file at ee71983ff
# collected 65 percent.
private MAXIMUM_BUILDS = 3_u8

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

# What `FrontendMemoryReclamationCompiler` saw when object code generation
# was about to start, after the compiler released its front end and ran its
# collections.
#
# The collector scans stacks, registers and the heap conservatively, and
# types, definitions and AST nodes can reach their `Program` (types
# keep `@program`, top-level defs and calls keep it as owner and scope). One
# stale word anywhere that names any of those objects therefore keeps the
# `Program` object itself reachable. Measured on issue #462: at 30adc19eb the
# `Program` was still reachable after four collections in 37 of 40 fresh
# processes on macOS arm64, held through a few hundred objects of about
# 900,000, while the compiler field and the current virtual files were nil.
# The stale words were addresses of fiber stacks that the runtime had
# unmapped and the collector's heap had since grown into, exclusive stack
# ends that are the first byte of a neighboring heap block, and plain stale
# pointers in roots no build controls. Removing the first two in the runtime
# still left the `Program` reachable in 3 of 16 processes.
#
# Record the two owners separately from the weak witness. A surviving
# witness lets us inspect selected tables even after the collections.
#
# What the release promises is that the bulk of the front end goes, so sample
# the build's own untyped and typed method definitions through weak references
# and count how many are gone. Heap totals cannot answer that inside a long spec
# process: garbage that earlier examples left behind is collected in the same
# window and counts as recovery, even while this build's AST is still held.
struct FrontEndReleaseObservation
  # How many of the sampled objects the collector took.
  record Census, sampled : UInt32, collected : UInt32 do
    def self.of(refs : Array(WeakRef(Crystal::Def))) : Census
      new(sampled: refs.size.to_u32, collected: refs.count(&.value.nil?).to_u32)
    end

    # An empty sample proves nothing, so it counts as zero.
    def percent : UInt8
      return 0_u8 if sampled.zero?
      (collected.to_u64 * 100_u64 // sampled).to_u8
    end

    def meets_target? : Bool
      percent >= MINIMUM_COLLECTED_PERCENT
    end

    def to_s(io : IO) : Nil
      io << collected << " of " << sampled
    end
  end

  getter collections : UInt64
  getter? compiler_program_cleared : Bool
  getter? current_files_cleared : Bool
  getter? program_collected : Bool
  getter? program_emptied : Bool
  getter definitions : Census
  getter instances : Census

  def initialize(*, @collections : UInt64, @program_collected : Bool, @program_emptied : Bool,
                 @compiler_program_cleared : Bool, @current_files_cleared : Bool,
                 @definitions : Census, @instances : Census)
  end

  def meets_collection_target? : Bool
    collections >= 4_u64 && definitions.meets_target? && instances.meets_target?
  end
end

# What one build of a series showed: at its own release, and after the last
# build of the series had run its collections.
record FrontEndBuildOutcome, met_at_release : Bool, collected_by_the_end : Bool do
  # A stale word can hide a release and cannot fake one, so one build that met
  # the target at its release proves that the release frees the front end. Every
  # build must be gone by the end, so a leak that is still held then fails. One
  # that was let go before then passes, and only the printed counts show it.
  def self.released?(outcomes : Array(FrontEndBuildOutcome)) : Bool
    outcomes.any?(&.met_at_release) && outcomes.all?(&.collected_by_the_end)
  end
end

private def require_release_observation(observation : FrontEndReleaseObservation?) : FrontEndReleaseObservation
  observation || fail "the compiler never reached the release before object code generation"
end

private def release_sample(*, definitions : UInt32 = 100_u32, instances : UInt32 = 100_u32,
                           sampled : UInt32 = 100_u32, collections : UInt64 = 4_u64) : FrontEndReleaseObservation
  FrontEndReleaseObservation.new(
    collections: collections, program_collected: true, program_emptied: true,
    compiler_program_cleared: true, current_files_cleared: true,
    definitions: FrontEndReleaseObservation::Census.new(sampled, definitions),
    instances: FrontEndReleaseObservation::Census.new(sampled, instances),
  )
end

class FrontendMemoryReclamationCompiler < Crystal::Compiler
  getter program_ref : WeakRef(Crystal::Program)?
  getter release_observation : FrontEndReleaseObservation?
  getter? owned_program_before_release : Bool = false
  getter? owned_virtual_files_before_release : Bool = false
  @definition_refs = [] of WeakRef(Crystal::Def)
  @instance_refs = [] of WeakRef(Crystal::Def)

  private def new_program(sources : Array(Crystal::Compiler::Source)) : Crystal::Program
    program = super
    @program_ref = WeakRef.new(program)
    program
  end

  # This is the last compiler callback after IR generation and before discard.
  # Keep only identity comparisons and weak references so the probe adds no
  # strong roots.
  private def snapshot_macro_run_stats(program : Crystal::Program) : Array(Crystal::Compiler::MacroRunStat)
    @owned_program_before_release = @program.same?(program)
    @owned_virtual_files_before_release = Crystal::VirtualFile.current_program_files.same?(program.virtual_files)
    sample_definitions(program)
    super
  end

  # Takes a weak reference to each untyped and typed method definition.
  @[NoInline]
  private def sample_definitions(program : Crystal::Program) : Nil
    @definition_refs.clear
    @instance_refs.clear
    each_front_end_type(program) do |type|
      if type.is_a?(Crystal::ModuleType)
        type.defs.try &.each_value do |overloads|
          overloads.each { |overload| @definition_refs << WeakRef.new(overload.def) }
        end
      end
      if type.is_a?(Crystal::DefInstanceContainer)
        type.def_instances?.try &.each_value { |typed_def| @instance_refs << WeakRef.new(typed_def) }
      end
    end
  end

  # Yields the types that `Program#release_semantic_only_data` walks.
  private def each_front_end_type(program : Crystal::Program, &block : Crystal::Type ->) : Nil
    visited = Set(UInt64).new
    each_front_end_type(program, visited, &block)
    program.file_modules.each_value { |file_module| each_front_end_type(file_module, visited, &block) }
  end

  private def each_front_end_type(type : Crystal::Type, visited : Set(UInt64), &block : Crystal::Type ->) : Nil
    return unless visited.add?(type.object_id)

    block.call(type)
    if type.is_a?(Crystal::GenericType)
      type.each_instantiated_type { |instance| each_front_end_type(instance, visited, &block) }
    end
    type.types?.try &.each_value { |nested| each_front_end_type(nested, visited, &block) }
    each_front_end_type(type.metaclass, visited, &block) unless type.metaclass?
    type.existing_virtual_type.try { |virtual_type| each_front_end_type(virtual_type, visited, &block) }
  end

  # Counts again, now that later collections have run.
  def outcome : FrontEndBuildOutcome
    FrontEndBuildOutcome.new(
      met_at_release: !!release_observation.try(&.meets_collection_target?),
      collected_by_the_end: FrontEndReleaseObservation::Census.of(@definition_refs).meets_target? &&
                            FrontEndReleaseObservation::Census.of(@instance_refs).meets_target?,
    )
  end

  private def return_free_memory_to_os : Nil
    compiler_program_cleared = @program.nil?
    current_files_cleared = Crystal::VirtualFile.current_program_files.nil?
    collections_before = Crystal::GCTuning.collection_number
    super
    collections = Crystal::GCTuning.collection_number - collections_before
    program_ref = @program_ref
    return if program_ref.nil?

    witness = program_ref.value
    @release_observation = FrontEndReleaseObservation.new(
      collections: collections,
      compiler_program_cleared: compiler_program_cleared,
      current_files_cleared: current_files_cleared,
      program_collected: witness.nil?,
      program_emptied: witness.nil? || FrontendMemoryReclamationCompiler.emptied?(witness),
      definitions: FrontEndReleaseObservation::Census.of(@definition_refs),
      instances: FrontEndReleaseObservation::Census.of(@instance_refs),
    )
  end

  # Checks the same tables as the populated Program fixture below.
  def self.emptied?(program : Crystal::Program) : Bool
    program.types?.nil? && program.file_modules.empty? && program.unions.empty? &&
      program.symbols.empty? && program.virtual_files.empty? && program.requires.empty? &&
      program.file_dependencies.empty? && program.compiled_macros_cache.empty? &&
      program.object.subclasses.empty?
  end
end

# A compiler that keeps a strong reference to the parsed AST across the
# release, the mistake `FrontEndReleaseObservation` exists to catch.
class AstRetainingCompiler < FrontendMemoryReclamationCompiler
  getter retained_node : Crystal::ASTNode?

  private def parse(program : Crystal::Program, sources : Array(Crystal::Compiler::Source)) : Crystal::ASTNode
    node = super
    @retained_node = node
    node
  end
end

# A compiler that keeps a strong reference to every typed method instance, the
# part of the front end that a leak in code generation would keep.
class InstanceRetainingCompiler < FrontendMemoryReclamationCompiler
  getter retained_instances = [] of Crystal::Def

  private def snapshot_macro_run_stats(program : Crystal::Program) : Array(Crystal::Compiler::MacroRunStat)
    each_front_end_type(program) do |type|
      next unless type.is_a?(Crystal::DefInstanceContainer)
      type.def_instances?.try &.each_value { |typed_def| retained_instances << typed_def }
    end
    super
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

# Builds *source* with a new compiler each time, until the builds show that the
# release frees the front end or `MAXIMUM_BUILDS` is reached. Each build must
# also hand over its Program and its tables. Prints the counts of a series that
# needed more than one build, so that a rising rate shows in the CI logs.
private def build_until_released(source : Crystal::Compiler::Source, directory : String,
                                 & : -> FrontendMemoryReclamationCompiler) : Array(FrontendMemoryReclamationCompiler)
  compilers = [] of FrontendMemoryReclamationCompiler
  MAXIMUM_BUILDS.times do |index|
    compiler = yield
    configure_release_compiler(compiler, release_units: 4, straight_through: true)
    compiler.build(source, lifecycle_executable_path(directory, "build-#{index}"))
    compiler.owned_program_before_release?.should be_true, "the compiler lost its Program before discard"
    compiler.owned_virtual_files_before_release?.should be_true, "the current virtual files changed before discard"
    compiler.program?.should be_nil
    Crystal::VirtualFile.current_program_files.should be_nil
    compilers << compiler
    {% if flag?(:gc_none) || flag?(:wasm32) %}
      return compilers
    {% end %}
    observation = require_release_observation(compiler.release_observation)
    observation.compiler_program_cleared?.should be_true, "the compiler still owned its Program at collection"
    observation.current_files_cleared?.should be_true, "virtual files were still current at collection"
    observation.program_emptied?.should be_true, "a surviving Program kept a front-end table"
    observation.collections.should be >= 4_u64
    observation.definitions.sampled.should be > 1000_u32
    observation.instances.sampled.should be > 1000_u32
    break if FrontEndBuildOutcome.released?(compilers.map(&.outcome))
  end
  STDERR.puts "front-end release: #{describe_builds(compilers)}" if compilers.size > 1
  compilers
end

private def describe_builds(compilers : Array(FrontendMemoryReclamationCompiler)) : String
  compilers.join("; ") do |compiler|
    observation = require_release_observation(compiler.release_observation)
    "#{compiler.class} collected #{observation.definitions} definitions and #{observation.instances} instances, #{compiler.outcome.collected_by_the_end ? "gone" : "still held"} at the end"
  end
end

describe "Compiler front-end memory lifecycle" do
  around_each do |example|
    with_gc_tuning_state_restored { example.run }
  end

  describe FrontEndReleaseObservation do
    describe "#meets_collection_target?" do
      context "at the boundary of the collection target" do
        it "accepts 75 percent of both samples after four collections" do
          edge = release_sample(definitions: 75_u32, instances: 75_u32, collections: 4_u64)
          edge.definitions.percent.should eq(75_u8)
          edge.instances.percent.should eq(75_u8)
          edge.meets_collection_target?.should be_true
        end
      end

      context "just past the boundary of the collection target" do
        it "refuses one definition less than 75 percent" do
          release_sample(definitions: 74_u32).meets_collection_target?.should be_false
        end

        it "refuses one instance less than 75 percent" do
          release_sample(instances: 74_u32).meets_collection_target?.should be_false
        end

        it "refuses a fraction below 75 percent" do
          short = release_sample(definitions: 749_u32, instances: 1000_u32, sampled: 1000_u32)
          short.definitions.percent.should eq(74_u8)
          short.meets_collection_target?.should be_false
        end

        it "refuses three collections even with every definition collected" do
          release_sample(collections: 3_u64).meets_collection_target?.should be_false
        end
      end

      it "refuses an empty sample and a sample with nothing collected" do
        release_sample(definitions: 0_u32, instances: 0_u32, sampled: 0_u32).meets_collection_target?.should be_false
        release_sample(definitions: 0_u32).meets_collection_target?.should be_false
        release_sample(instances: 0_u32).meets_collection_target?.should be_false
      end

      it "handles the full width of the counters" do
        full = release_sample(definitions: UInt32::MAX, instances: UInt32::MAX, sampled: UInt32::MAX, collections: UInt64::MAX)
        full.definitions.percent.should eq(100_u8)
        full.meets_collection_target?.should be_true
      end
    end

    it "fails when the release observation is missing" do
      expect_raises(Spec::AssertionFailed, /\Athe compiler never reached the release before object code generation\z/) do
        require_release_observation(nil)
      end
    end
  end

  describe FrontEndBuildOutcome do
    describe ".released?" do
      clean = FrontEndBuildOutcome.new(met_at_release: true, collected_by_the_end: true)
      hidden = FrontEndBuildOutcome.new(met_at_release: false, collected_by_the_end: true)
      held = FrontEndBuildOutcome.new(met_at_release: false, collected_by_the_end: false)

      it "accepts a clean first build" do
        FrontEndBuildOutcome.released?([clean]).should be_true
      end

      context "at the boundary, where only the last build is clean" do
        it "accepts a series whose earlier builds a stale word hid" do
          FrontEndBuildOutcome.released?([hidden, hidden, clean]).should be_true
        end
      end

      context "just past the boundary, without a clean build or with a leak" do
        it "refuses a series without a build that met the target at its release" do
          FrontEndBuildOutcome.released?([] of FrontEndBuildOutcome).should be_false
          FrontEndBuildOutcome.released?([hidden, hidden, hidden]).should be_false
        end

        it "refuses a leak in one build of a series, first or later" do
          FrontEndBuildOutcome.released?([held, clean, clean]).should be_false
          FrontEndBuildOutcome.released?([clean, held]).should be_false
        end
      end
    end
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

          builds = build_until_released(source, directory) { FrontendMemoryReclamationCompiler.new }
          {% unless flag?(:gc_none) || flag?(:wasm32) %}
            FrontEndBuildOutcome.released?(builds.map(&.outcome)).should be_true, describe_builds(builds)
          {% end %}

          # Also verify constrained partition workers (workers < parts) with early plan disposal.
          throttled_compiler = configure_release_compiler(Crystal::Compiler.new, release_units: 4, release_partition_workers: 2, straight_through: true)
          throttled_exe = lifecycle_executable_path(directory, "throttled")
          throttled_compiler.build(source, throttled_exe)
          throttled_compiler.program?.should be_nil

          compile_bytes = File.read(compile_exe)
          build_exes = builds.map_with_index { |_, index| lifecycle_executable_path(directory, "build-#{index}") }
          build_exes.each { |build_exe| File.read(build_exe).should eq(compile_bytes) }
          File.read(throttled_exe).should eq(compile_bytes)
          Process.capture(compile_exe).should eq(LIFECYCLE_OUTPUT)
          Process.capture(build_exes.first).should eq(LIFECYCLE_OUTPUT)
          Process.capture(throttled_exe).should eq(LIFECYCLE_OUTPUT)
        end
      end

      it "keeps @program in incremental builds so signatures and cache save succeed" do
        with_tempfile("frontend_memory_incremental") do |directory|
          Dir.mkdir_p(directory)
          program_path = File.join(directory, "program.cr")
          File.write(program_path, LIFECYCLE_PROGRAM)
          source = Crystal::Compiler::Source.new(program_path, File.read(program_path))

          compiler = FrontendMemoryReclamationCompiler.new
          configure_release_compiler(compiler, release_units: 2, incremental: true)
          exe = lifecycle_executable_path(directory, "inc")
          compiler.build(source, exe)
          program = compiler.program?
          if program.nil?
            fail "an incremental build released its Program"
          end
          witness_ref = compiler.program_ref
          if witness_ref.nil?
            fail "the compiler never created a Program"
          end
          witness_ref.value.should be(program)
          program.types?.should_not be_nil
          program.types.has_key?("Pair").should be_true
          program.requires.includes?(program_path).should be_true, "incremental Program lost its source"
          compiler.release_observation.should be_nil
          Process.capture(exe).should eq(LIFECYCLE_OUTPUT)
        end
      end
    {% end %}

    {% if (flag?(:darwin) || (flag?(:linux) && !flag?(:android))) && !flag?(:gc_none) %}
      # https://github.com/crimson-knight/crystal/issues/462 permits quarantining
      # this observation. The conservative collector can trace stale stack words.
      # https://github.com/crimson-knight/crystal/issues/463 tracks the weak link.
      pending "clears the Program weak reference before object generation (conservative collector, #463)" do
        with_tempfile("frontend_memory_weak_reference") do |directory|
          Dir.mkdir_p(directory)
          program_path = File.join(directory, "program.cr")
          File.write(program_path, LIFECYCLE_PROGRAM)
          source = Crystal::Compiler::Source.new(program_path, File.read(program_path))
          compiler = FrontendMemoryReclamationCompiler.new
          configure_release_compiler(compiler, release_units: 4, straight_through: true)
          compiler.build(source, lifecycle_executable_path(directory, "build"))
          require_release_observation(compiler.release_observation).program_collected?.should be_true
        end
      end

      # The two controls get as many builds as the release example does.
      it "refuses every build of a compiler that still holds its AST" do
        with_tempfile("frontend_memory_retained_ast") do |directory|
          Dir.mkdir_p(directory)
          program_path = File.join(directory, "program.cr")
          File.write(program_path, LIFECYCLE_PROGRAM)
          source = Crystal::Compiler::Source.new(program_path, File.read(program_path))

          retaining = [] of AstRetainingCompiler
          builds = build_until_released(source, directory) { AstRetainingCompiler.new.tap { |compiler| retaining << compiler } }
          builds.size.should eq(MAXIMUM_BUILDS)
          retaining.each(&.retained_node.should_not be_nil)
          builds.each do |build|
            build.outcome.should eq(FrontEndBuildOutcome.new(met_at_release: false, collected_by_the_end: false)), describe_builds(builds)
            require_release_observation(build.release_observation).program_collected?.should be_false
          end
          Process.capture(lifecycle_executable_path(directory, "build-0")).should eq(LIFECYCLE_OUTPUT)
        end
      end

      it "refuses every build of a compiler that still holds its typed method instances" do
        with_tempfile("frontend_memory_retained_instances") do |directory|
          Dir.mkdir_p(directory)
          program_path = File.join(directory, "program.cr")
          File.write(program_path, LIFECYCLE_PROGRAM)
          source = Crystal::Compiler::Source.new(program_path, File.read(program_path))

          retaining = [] of InstanceRetainingCompiler
          builds = build_until_released(source, directory) { InstanceRetainingCompiler.new.tap { |compiler| retaining << compiler } }
          builds.size.should eq(MAXIMUM_BUILDS)
          retaining.each(&.retained_instances.size.should be > 1000)
          builds.each do |build|
            build.outcome.should eq(FrontEndBuildOutcome.new(met_at_release: false, collected_by_the_end: false)), describe_builds(builds)
            require_release_observation(build.release_observation).instances.collected.should eq(0_u32)
          end
          Process.capture(lifecycle_executable_path(directory, "build-0")).should eq(LIFECYCLE_OUTPUT)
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
      program.file_module("sample.cr")
      program.union_of(program.int32, program.string)
      program.requires << "sample.cr"
      program.file_dependencies["sample.cr"] << "dependency.cr"
      manifest = Crystal::Program::MacroCompilation.new([] of Crystal::Program::RequireWithTimestamp,
        Crystal::MacroProgramInputs.new([] of String), "", "", "", "", [] of String)
      program.compiled_macros_cache["macro.cr"] = Crystal::Program::CompiledMacroRun.new("macro", Time::Span.zero, false, manifest, "macro")
      program.symbols << "sample_symbol"
      macro_node = Crystal::Macro.new("m", [] of Crystal::Arg, Crystal::Nop.new)
      program.virtual_files << Crystal::VirtualFile.new(macro_node, "code", nil)
      program.types?.should_not be_nil
      program.types.empty?.should be_false
      program.file_modules.empty?.should be_false
      program.unions.empty?.should be_false
      program.requires.empty?.should be_false
      program.file_dependencies.empty?.should be_false
      program.compiled_macros_cache.empty?.should be_false
      program.virtual_files.empty?.should be_false
      program.symbols.empty?.should be_false
      program.object.subclasses.empty?.should be_false

      program.release_after_codegen

      program.types?.nil?.should be_true
      program.file_modules.empty?.should be_true
      program.unions.empty?.should be_true
      program.requires.empty?.should be_true
      program.file_dependencies.empty?.should be_true
      program.compiled_macros_cache.empty?.should be_true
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
