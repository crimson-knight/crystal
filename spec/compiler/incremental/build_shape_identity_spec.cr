require "../../spec_helper"
require "digest/sha256"

# One build-shape setting of the compiler, with the value an incremental
# build starts from and the value it is flipped to.
#
# A setting that can change what the compiler writes must be part of the
# cache identity (`Crystal::Compiler#build_shape_identity`): after the flip,
# with the executable of the build before still at the output path, the
# build is a real build. It keeps nothing of the old executable, and the
# program does what a build from an empty cache makes it do.
#
# The executable is not compared byte for byte with the clean build's: an
# incremental build keeps the type ids of the build before
# (`Crystal::StableNumbering`), so after some flips one object differs from
# the clean build's in those numbers alone.
#
# A setting that only changes how the compiler works (thread counts, memory
# budgets) must leave every cached object file and the executable alone.
#
# Most rows build `SMALL_PROGRAM`, which has no prelude and builds in a
# fraction of a second, yet gives a different executable for the
# optimization levels, the number of release units, release partitions,
# release islands, the segment size and owner-shape sharing. Block-instance
# sharing changes no program without the prelude found so far, so its row
# builds `PRELUDE_PROGRAM`. Clean builds are shared between rows that need
# the same one.

# The settings of one build: what is set on the compiler, and in the
# environment while it builds.
private record ShapeValue,
  name : String,
  configure : Crystal::Compiler -> Nil,
  environment : Hash(String, String) = {} of String => String,
  debug : Crystal::Debug = Crystal::Debug::None do
  # Whether two clean builds with these settings give the same executable:
  # debug information records the modification time of every object file.
  def repeatable? : Bool
    debug.none?
  end

  # These settings with *more* applied after them, named *name*.
  def and(name : String, more : Crystal::Compiler -> Nil) : ShapeValue
    configure = @configure
    copy_with(name: name, configure: ->(compiler : Crystal::Compiler) { configure.call(compiler); more.call(compiler) })
  end
end

# What a setting does to the build.
private enum ShapeEffect
  # It can change what the build writes, so it is part of the identity.
  ChangesTheOutput
  # It changes only how the compiler works, so it is not.
  LeavesTheOutput
end

# Which program a row builds.
private enum ShapeProgramSource
  Small
  WithPrelude
end

private record BuildShapeSetting,
  description : String,
  base_value : ShapeValue,
  flipped_value : ShapeValue,
  effect : ShapeEffect,
  program_source : ShapeProgramSource = ShapeProgramSource::Small

private def shape_changing(description : String, base : ShapeValue, flipped : ShapeValue,
                           program_source : ShapeProgramSource = ShapeProgramSource::Small) : BuildShapeSetting
  BuildShapeSetting.new(description, base, flipped, ShapeEffect::ChangesTheOutput, program_source)
end

private def shape_neutral(description : String, base : ShapeValue, flipped : ShapeValue) : BuildShapeSetting
  BuildShapeSetting.new(description, base, flipped, ShapeEffect::LeavesTheOutput)
end

private def configured(name : String, &block : Crystal::Compiler -> Nil) : ShapeValue
  ShapeValue.new(name, block)
end

private def with_environment(name : String, environment : Hash(String, String)) : ShapeValue
  ShapeValue.new(name, ->(compiler : Crystal::Compiler) { nil }, environment)
end

private def with_debug(name : String, debug : Crystal::Debug, &block : Crystal::Compiler -> Nil) : ShapeValue
  ShapeValue.new(name, block, debug: debug)
end

private def optimized_at(mode : Crystal::Compiler::OptimizationMode) : ShapeValue
  configured("-#{mode}") { |compiler| compiler.optimization_mode = mode; nil }
end

private DEFAULT                    = configured("default") { nil }
private RELEASE                    = configured("--release") { |compiler| compiler.release!; nil }
private DEBUG_WITHOUT_DSYMUTIL     = with_debug("--debug --no-dsymutil", Crystal::Debug::All) { |compiler| compiler.dsymutil = false; nil }
private DEBUG_WITH_DSYMUTIL        = with_debug("--debug --dsymutil", Crystal::Debug::All) { |compiler| compiler.dsymutil = true; nil }
private RELEASE_WITHOUT_PARTITIONS = RELEASE.and("--release --no-release-partitions", ->(compiler : Crystal::Compiler) { compiler.release_partitions = false; nil })

# A directory on no search path, for the environment rows.
private EXTRA_DIRECTORY = File.join(Dir.tempdir, "build_shape_identity_extra")

# A CPU other than the baseline, a feature to turn off and a linker option
# that changes the executable, each one the host's LLVM target and linker know.
private OTHER_CPU        = {% if flag?(:aarch64) %}"apple-a13"{% else %}"x86-64-v2"{% end %}
private OTHER_FEATURES   = {% if flag?(:aarch64) %}"-neon"{% else %}"-avx"{% end %}
private OTHER_LINK_FLAGS = {% if flag?(:darwin) %}"-Wl,-headerpad,0x4000"{% else %}"-Wl,--build-id=0x0123456789abcdef"{% end %}

# A new build-shape flag is one line here.
private LIST_OF_BUILD_SHAPE_SETTINGS = [
  shape_changing("--release", DEFAULT, RELEASE),
  shape_changing("--release turned off", RELEASE, DEFAULT),
  shape_changing("-O0 to -O1", optimized_at(:o0), optimized_at(:o1)),
  shape_changing("-O1 to -O2", optimized_at(:o1), optimized_at(:o2)),
  shape_changing("-O2 to -O3", optimized_at(:o2), optimized_at(:o3)),
  shape_changing("-O3 to -Os", optimized_at(:o3), optimized_at(:os)),
  shape_changing("-Os to -Oz", optimized_at(:os), optimized_at(:oz)),
  shape_changing("--single-module", DEFAULT, configured("--single-module") { |compiler| compiler.single_module = true; nil }),
  shape_changing("--release-units 8 to 4", RELEASE, RELEASE.and("--release --release-units 4", ->(compiler : Crystal::Compiler) { compiler.release_units = 4; nil })),
  shape_changing("--release-units 8 to 1", RELEASE, RELEASE.and("--release --release-units 1", ->(compiler : Crystal::Compiler) { compiler.release_units = 1; nil })),
  shape_changing("--no-release-partitions", RELEASE, RELEASE_WITHOUT_PARTITIONS),
  shape_changing("--no-release-islands", RELEASE_WITHOUT_PARTITIONS,
    RELEASE_WITHOUT_PARTITIONS.and("--release --no-release-partitions --no-release-islands", ->(compiler : Crystal::Compiler) { compiler.release_islands = false; nil })),
  shape_changing("--mcpu", DEFAULT, configured("--mcpu #{OTHER_CPU}") { |compiler| compiler.mcpu = OTHER_CPU; nil }),
  shape_changing("--mcpu with --release", RELEASE, RELEASE.and("--release --mcpu #{OTHER_CPU}", ->(compiler : Crystal::Compiler) { compiler.mcpu = OTHER_CPU; nil })),
  shape_changing("--mattr", RELEASE, RELEASE.and("--release --mattr", ->(compiler : Crystal::Compiler) { compiler.mattr = OTHER_FEATURES; nil })),
  shape_changing("--mcmodel", DEFAULT, configured("--mcmodel large") { |compiler| compiler.mcmodel = LLVM::CodeModel::Large; nil }),
  shape_changing("--frame-pointers always", DEFAULT, configured("--frame-pointers always") { |compiler| compiler.frame_pointers = Crystal::FramePointers::Always; nil }),
  shape_changing("-D with a flag the program reads", DEFAULT, configured("-D shape_probe") { |compiler| compiler.flags << "shape_probe"; nil }),
  shape_changing("--link-flags", DEFAULT, configured("--link-flags") { |compiler| compiler.link_flags = OTHER_LINK_FLAGS; nil }),
  shape_changing("--debug", DEFAULT, with_debug("--debug", Crystal::Debug::All) { nil }),
  shape_changing("--no-debug", with_debug("--debug", Crystal::Debug::All) { nil }, DEFAULT),
  shape_changing("--module-segment-instructions", DEFAULT,
    configured("--module-segment-instructions 200") { |compiler| compiler.module_segment_instructions = 200; nil }),
  shape_changing("CRYSTAL_SHARE_OWNER_SHAPES=0", DEFAULT, with_environment("CRYSTAL_SHARE_OWNER_SHAPES=0", {"CRYSTAL_SHARE_OWNER_SHAPES" => "0"})),
  shape_changing("CRYSTAL_SHARE_BLOCK_INSTANCES=0", DEFAULT, with_environment("CRYSTAL_SHARE_BLOCK_INSTANCES=0", {"CRYSTAL_SHARE_BLOCK_INSTANCES" => "0"}),
    ShapeProgramSource::WithPrelude),
  shape_changing("CRYSTAL_PATH", DEFAULT,
    with_environment("CRYSTAL_PATH", {"CRYSTAL_PATH" => "#{Crystal::CrystalPath.default_path}#{Process::PATH_DELIMITER}#{EXTRA_DIRECTORY}"})),
  shape_changing("CRYSTAL_LIBRARY_PATH", DEFAULT,
    with_environment("CRYSTAL_LIBRARY_PATH", {"CRYSTAL_LIBRARY_PATH" => [ENV["CRYSTAL_LIBRARY_PATH"]?, EXTRA_DIRECTORY].compact.join(Process::PATH_DELIMITER)})),
  shape_changing("CC", DEFAULT, with_environment("CC", {"CC" => "cc"})),
  shape_neutral("--threads", DEFAULT, configured("--threads 1") { |compiler| compiler.n_threads = 1; nil }),
  shape_neutral("--threads with --release", RELEASE, RELEASE.and("--release --threads 1", ->(compiler : Crystal::Compiler) { compiler.n_threads = 1; nil })),
  # The whole-module cache of a partitioned release unit changes no object.
  shape_neutral("CRYSTAL_RELEASE_MODULE_BC=1", RELEASE,
    RELEASE.copy_with(name: "--release with CRYSTAL_RELEASE_MODULE_BC=1", environment: {"CRYSTAL_RELEASE_MODULE_BC" => "1"})),
  shape_neutral("--release-partition-workers", RELEASE, RELEASE.and("--release --release-partition-workers 1", ->(compiler : Crystal::Compiler) { compiler.release_partition_workers = 1; nil })),
  shape_neutral("--memory-budget", DEFAULT, configured("--memory-budget 2G") { |compiler| compiler.memory_budget = Crystal::MemoryBudget.parse("2G"); nil }),
  shape_neutral("--object-memory-budget", DEFAULT, configured("--object-memory-budget 64") { |compiler| compiler.codegen_worker_memory_budget_bytes = 64_i64 * 1024 * 1024; nil }),
  shape_neutral("--no-object-stage-handoff", configured("--object-stage-handoff") { |compiler| compiler.object_stage_handoff = true; nil },
    configured("--no-object-stage-handoff") { |compiler| compiler.object_stage_handoff = false; nil }),
  shape_neutral("--error-trace", DEFAULT, configured("--error-trace") { |compiler| compiler.show_error_trace = true; nil }),
  shape_neutral("--resident-modules", DEFAULT, configured("--resident-modules 1") { |compiler| compiler.resident_modules = 1; nil }),
  shape_neutral("--resident-ir-mb", DEFAULT, configured("--resident-ir-mb 1") { |compiler| compiler.resident_ir_megabytes = 1; nil }),
  shape_neutral("-D with a flag the program does not read", DEFAULT, configured("-D unused_flag") { |compiler| compiler.flags << "unused_flag"; nil }),
]

# Settings in the identity that no row above builds: `--static` cannot link
# on macOS, and `--dsymutil` changes the `.dwarf` companion, not the
# executable (it has an example of its own below). `--straight-through`
# cannot be combined with `--incremental` (its own examples are in
# spec/compiler/codegen/straight_through_spec.cr). Each still has to change
# the identity.
private LIST_OF_SETTINGS_CHECKED_IN_THE_IDENTITY_ONLY = [
  shape_changing("--static", DEFAULT, configured("--static") { |compiler| compiler.static = true; nil }),
  shape_changing("--dsymutil", DEBUG_WITHOUT_DSYMUTIL, DEBUG_WITH_DSYMUTIL),
  shape_changing("--wasm-names", DEFAULT, configured("--wasm-names") { |compiler| compiler.wasm_names = true; nil }),
  shape_changing("--straight-through", DEFAULT, configured("--straight-through") { |compiler| compiler.straight_through = true; nil }),
]

# No prelude: every row builds it several times. The functions of `Ledger`
# that are never inlined give the optimizer, the release partitions and the
# segment size something to arrange, `Crystal::Mica` is a namespace that
# release islands move, and `Cat` and `Dog` share their functions by owner
# shape.
private SMALL_PROGRAM = <<-CRYSTAL
  require "primitives"

  lib LibC
    fun printf(format : UInt8*, ...) : Int32
  end

  class String
    def to_unsafe : UInt8*
      pointerof(@c)
    end
  end

  class Account
    def initialize(@balance : Int32)
    end

    def deposit(amount : Int32) : Nil
      @balance = @balance &+ amount
    end

    def balance : Int32
      @balance
    end
  end

  class Box(T)
    def initialize(@value : T)
    end

    def value : T
      @value
    end

    def twice(&)
      yield @value
      yield @value
    end
  end

  class Cat
    def initialize(@weight : Int32, @age : Int32)
    end

    def weight : Int32
      @weight
    end

    def score : Int32
      @weight &* 3 &+ @age
    end
  end

  class Dog
    def initialize(@weight : Int32, @age : Int32)
    end

    def weight : Int32
      @weight
    end

    def score : Int32
      @weight &* 3 &+ @age
    end
  end

  module Crystal::Mica
    @[NoInline]
    def self.mix(value : Int32) : Int32
      index = 0
      while index < 16
        value = (value &* 31) ^ value.unsafe_shr(5)
        index = index &+ 1
      end
      value
    end
  end

  class Ledger
    {% for index in 0...24 %}
      @[NoInline]
      def self.step{{index}}(value : Int32) : Int32
        total = value
        count = 0
        while count < {{index + 3}}
          total = (total &* {{index * 2 + 3}}) ^ total.unsafe_shr({{index % 5 + 1}})
          count = count &+ 1
        end
        Crystal::Mica.mix(total)
      end
    {% end %}
  end

  fun main(argc : Int32, argv : UInt8**) : Int32
    account = Account.new(argc)
    value = argc
    {% for index in 0...24 %}
      value = Ledger.step{{index}}(value)
    {% end %}
    Box.new(value).twice { |each_value| account.deposit(each_value) }
    Box.new(account.balance.to_u32!).twice { |each_value| account.deposit(each_value.to_i32!) }
    Box.new(Account.new(3)).twice { |each_account| account.deposit(each_account.balance) }
    account.deposit(Cat.new(argc, 2).score &+ Dog.new(argc, 3).score)
    Box.new(value).twice { |each_value| account.deposit(each_value &+ 1) }
    Box.new(value).twice { |each_value| account.deposit(each_value &+ 2) }
    LibC.printf("%d\\n", account.balance)
    {% if flag?(:shape_probe) %}
      LibC.printf("shape_probe is set\\n")
    {% end %}
    0
  end
  CRYSTAL

private PRELUDE_PROGRAM = <<-CRYSTAL
  class Account
    getter balance : Int64

    def initialize(@name : String, @balance : Int64)
    end

    def deposit(amount : Int64) : Nil
      @balance += amount
    end

    def summary : String
      "\#{@name}: \#{@balance.to_s.rjust(6, '0')}"
    end
  end

  list_of_accounts = [Account.new("first", 10_i64), Account.new("second", 32_i64)]
  list_of_accounts.each { |account| account.deposit(ARGV.size.to_i64 + 5) }
  puts list_of_accounts.map(&.summary).join(", ")
  CRYSTAL

# The executable of one build, and the cached object files it was linked from.
private record BuiltProgram, executable_digest : String, output : String,
  object_modification_times : Hash(String, Time), kept_the_executable : Bool do
  def kept_the_executable? : Bool
    kept_the_executable
  end
end

private class ShapeProgram
  getter program : String
  getter executable : String
  getter program_source : ShapeProgramSource

  def initialize(directory : String, @program_source : ShapeProgramSource)
    Dir.mkdir_p(directory)
    @program = File.join(directory, "program.cr")
    @executable = File.join(directory, "program")
    File.write(@program, @program_source.small? ? SMALL_PROGRAM : PRELUDE_PROGRAM)
  end

  def cache_directory : String
    Crystal::CacheDir.instance.directory_for(@program)
  end

  # Builds incrementally. Debug information is off unless *value* turns it
  # on: an executable with debug information records the modification time
  # of every object file, so two builds from an empty cache would differ.
  def build(value : ShapeValue) : BuiltProgram
    compiler = ShapeProgram.compiler_for(value, @program_source)
    with_environment(value.environment) do
      compiler.compile(Crystal::Compiler::Source.new(@program, File.read(@program)), @executable)
    end
    BuiltProgram.new(
      executable_digest: Digest::SHA256.new.file(@executable).hexfinal,
      output: Process.capture(@executable),
      object_modification_times: list_of_objects.to_h { |filename| {File.basename(filename), File.info(filename).modification_time} },
      kept_the_executable: compiler.compilation_skipped? || compiler.link_skipped?)
  end

  def self.compiler_for(value : ShapeValue, program_source : ShapeProgramSource) : Crystal::Compiler
    compiler = Crystal::Compiler.new
    compiler.incremental = true
    compiler.debug = value.debug
    compiler.dsymutil = false
    compiler.n_threads = 2
    compiler.prelude = "empty" if program_source.small?
    value.configure.call(compiler)
    compiler
  end

  private def list_of_objects : Array(String)
    Dir.children(cache_directory).select(&.ends_with?(".o")).sort!.map { |child| File.join(cache_directory, child) }
  end
end

private def with_environment(environment : Hash(String, String), &)
  list_of_previous_values = environment.keys.to_h { |name| {name, ENV[name]?} }
  environment.each { |name, value| ENV[name] = value }
  begin
    yield
  ensure
    list_of_previous_values.each { |name, value| ENV[name] = value }
  end
end

private def build_shape_identity(value : ShapeValue, program_source : ShapeProgramSource) : String
  with_environment(value.environment) { ShapeProgram.compiler_for(value, program_source).build_shape_identity }
end

# Clean builds (from an empty cache) by program and settings, shared by the
# rows that compare with the same one.
private CLEAN_BUILDS = {} of {ShapeProgramSource, String} => BuiltProgram

private def clean_build(directory : String, program_source : ShapeProgramSource, value : ShapeValue) : BuiltProgram
  CLEAN_BUILDS[{program_source, value.name}] ||= begin
    ShapeProgram.new(File.join(directory, "clean_#{value.name.gsub(/\W+/, "_")}"), program_source).build(value)
  end
end

describe "Compiler with --incremental: build-shape settings and the cache identity" do
  it "changes the identity for every setting that can change the output" do
    (LIST_OF_BUILD_SHAPE_SETTINGS + LIST_OF_SETTINGS_CHECKED_IN_THE_IDENTITY_ONLY).each do |setting|
      next unless setting.effect.changes_the_output?

      base_identity = build_shape_identity(setting.base_value, setting.program_source)
      flipped_identity = build_shape_identity(setting.flipped_value, setting.program_source)
      fail "#{setting.description} leaves the identity as it was" if base_identity == flipped_identity
    end
  end

  it "writes the .dwarf companion when --dsymutil is flipped on, keeping the executable" do
    {% if flag?(:darwin) %}
      with_tempfile("shape_dsymutil") do |directory|
        shape_program = ShapeProgram.new(directory, ShapeProgramSource::Small)
        companion = "#{shape_program.executable}.dwarf"

        before_the_flip = shape_program.build(DEBUG_WITHOUT_DSYMUTIL)
        File.exists?(companion).should be_false
        after_the_flip = shape_program.build(DEBUG_WITH_DSYMUTIL)
        File.exists?(companion).should be_true
        after_the_flip.output.should eq(before_the_flip.output)
      end
    {% end %}
  end

  LIST_OF_BUILD_SHAPE_SETTINGS.each do |setting|
    if setting.effect.changes_the_output?
      it "builds again, as an empty cache would, after #{setting.description} changes" do
        with_tempfile("shape_#{setting.description.gsub(/\W+/, "_")}") do |directory|
          program_source = setting.program_source
          clean_base = clean_build(directory, program_source, setting.base_value)
          clean_flipped = clean_build(directory, program_source, setting.flipped_value)
          the_setting_changes_this_program = !setting.base_value.repeatable? || !setting.flipped_value.repeatable? ||
                                             clean_flipped.executable_digest != clean_base.executable_digest

          shape_program = ShapeProgram.new(File.join(directory, "incremental"), program_source)
          before_the_flip = shape_program.build(setting.base_value)
          before_the_flip.output.should eq(clean_base.output)
          before_the_flip.executable_digest.should eq(clean_base.executable_digest) if setting.base_value.repeatable?

          after_the_flip = shape_program.build(setting.flipped_value)
          after_the_flip.output.should eq(clean_flipped.output)
          if the_setting_changes_this_program
            after_the_flip.kept_the_executable?.should be_false
            after_the_flip.executable_digest.should_not eq(before_the_flip.executable_digest)
          else
            # On this target the setting leaves the program as it was, so
            # the executable in place is the right one.
            after_the_flip.executable_digest.should eq(clean_flipped.executable_digest)
          end

          after_the_flip_back = shape_program.build(setting.base_value)
          after_the_flip_back.output.should eq(clean_base.output)
          if the_setting_changes_this_program
            after_the_flip_back.kept_the_executable?.should be_false
            after_the_flip_back.executable_digest.should_not eq(after_the_flip.executable_digest)
          else
            after_the_flip_back.executable_digest.should eq(clean_base.executable_digest)
          end
        end
      end
    else
      it "reuses every object file after #{setting.description} changes" do
        with_tempfile("shape_#{setting.description.gsub(/\W+/, "_")}") do |directory|
          shape_program = ShapeProgram.new(directory, setting.program_source)

          before_the_flip = shape_program.build(setting.base_value)
          after_the_flip = shape_program.build(setting.flipped_value)
          after_the_flip.kept_the_executable?.should be_true
          after_the_flip.object_modification_times.should eq(before_the_flip.object_modification_times)
          after_the_flip.executable_digest.should eq(before_the_flip.executable_digest)
          after_the_flip.output.should eq(before_the_flip.output)
        end
      end
    end
  end
end

describe Crystal::Compiler do
  it "binds the effective parser to the executable independently of its selection" do
    compiler = Crystal::Compiler.new
    original = compiler.build_shape_identity
    facts = Crystal::ParseRules::ROUTE.transform_values { true }
    compiler.parse_mode = Crystal::ParseMode.select(facts, nil)
    ordered = compiler.build_shape_identity
    ordered.should_not eq(original)
    compiler.parse_mode = Crystal::ParseMode.select(facts, "0")
    compiler.build_shape_identity.should eq(ordered)
    compiler.parse_mode = Crystal::ParseMode.select(facts, "")
    compiler.build_shape_identity.should_not eq(ordered)
    compiler.build_shape_identity.should_not eq(original)
    compiler.parse_mode = nil
    compiler.build_shape_identity.should eq(original)
  end
end
