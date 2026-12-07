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
private record BuildShapeSetting,
  description : String,
  apply_base_value : Crystal::Compiler -> Nil,
  apply_flipped_value : Crystal::Compiler -> Nil,
  changes_the_output : Bool

private def shape_changing(description : String, base : Crystal::Compiler -> Nil, flipped : Crystal::Compiler -> Nil) : BuildShapeSetting
  BuildShapeSetting.new(description, base, flipped, changes_the_output: true)
end

private def shape_neutral(description : String, base : Crystal::Compiler -> Nil, flipped : Crystal::Compiler -> Nil) : BuildShapeSetting
  BuildShapeSetting.new(description, base, flipped, changes_the_output: false)
end

private NOTHING = ->(compiler : Crystal::Compiler) { nil }
private RELEASE = ->(compiler : Crystal::Compiler) { compiler.release!; nil }

private def optimized_at(mode : Crystal::Compiler::OptimizationMode) : Crystal::Compiler -> Nil
  ->(compiler : Crystal::Compiler) { compiler.optimization_mode = mode; nil }
end

# A new build-shape flag is one line here.
private LIST_OF_BUILD_SHAPE_SETTINGS = [
  shape_changing("--release", NOTHING, RELEASE),
  shape_changing("--release turned off", RELEASE, NOTHING),
  shape_changing("-O0 to -O1", optimized_at(:o0), optimized_at(:o1)),
  shape_changing("-O1 to -O2", optimized_at(:o1), optimized_at(:o2)),
  shape_changing("-O2 to -O3", optimized_at(:o2), optimized_at(:o3)),
  shape_changing("-O3 to -Os", optimized_at(:o3), optimized_at(:os)),
  shape_changing("-Os to -Oz", optimized_at(:os), optimized_at(:oz)),
  shape_changing("--single-module", NOTHING, ->(compiler : Crystal::Compiler) { compiler.single_module = true; nil }),
  shape_changing("--release-units 8 to 4", RELEASE, ->(compiler : Crystal::Compiler) { compiler.release!; compiler.release_units = 4; nil }),
  shape_changing("--no-release-partitions", RELEASE, ->(compiler : Crystal::Compiler) { compiler.release!; compiler.release_partitions = false; nil }),
  shape_changing("--no-release-islands",
    ->(compiler : Crystal::Compiler) { compiler.release!; compiler.release_partitions = false; nil },
    ->(compiler : Crystal::Compiler) { compiler.release!; compiler.release_partitions = false; compiler.release_islands = false; nil }),
  shape_changing("--mcpu", NOTHING, ->(compiler : Crystal::Compiler) { compiler.mcpu = "apple-a13"; nil }),
  shape_changing("--mcpu with --release", RELEASE, ->(compiler : Crystal::Compiler) { compiler.release!; compiler.mcpu = "apple-a13"; nil }),
  shape_changing("--frame-pointers always", NOTHING, ->(compiler : Crystal::Compiler) { compiler.frame_pointers = Crystal::FramePointers::Always; nil }),
  shape_changing("-D with a flag the program reads", NOTHING, ->(compiler : Crystal::Compiler) { compiler.flags << "shape_probe"; nil }),
  shape_neutral("--threads", NOTHING, ->(compiler : Crystal::Compiler) { compiler.n_threads = 1; nil }),
  shape_neutral("--threads with --release", RELEASE, ->(compiler : Crystal::Compiler) { compiler.release!; compiler.n_threads = 1; nil }),
  shape_neutral("--release-partition-workers", RELEASE, ->(compiler : Crystal::Compiler) { compiler.release!; compiler.release_partition_workers = 1; nil }),
  shape_neutral("--memory-budget", NOTHING, ->(compiler : Crystal::Compiler) { compiler.memory_budget = Crystal::MemoryBudget.parse("2G"); nil }),
]

private PROGRAM_SOURCE = <<-CRYSTAL
  require "./helper"

  class Account
    getter balance : Int64

    def initialize(@name : String, @balance : Int64)
    end

    def deposit(amount : Int64) : Nil
      @balance += amount
    end

    def summary : String
      "\#{@name}: \#{Helper.format(@balance)}"
    end
  end

  list_of_accounts = [Account.new("first", 10_i64), Account.new("second", 32_i64)]
  list_of_accounts.each { |account| account.deposit(ARGV.size.to_i64 + 5) }
  puts list_of_accounts.map(&.summary).join(", ")
  {% if flag?(:shape_probe) %}
    puts "shape_probe is set"
  {% end %}
  CRYSTAL

private HELPER_SOURCE = <<-CRYSTAL
  module Helper
    def self.format(value : Int64) : String
      value.to_s.rjust(6, '0')
    end
  end
  CRYSTAL

# The executable of one build, and the cached object files it was linked from.
private record BuiltProgram, executable_digest : String, output : String, object_modification_times : Hash(String, Time),
  kept_the_executable : Bool

private class ShapeProgram
  getter program : String
  getter executable : String

  def initialize(directory : String)
    Dir.mkdir_p(directory)
    @program = File.join(directory, "program.cr")
    @executable = File.join(directory, "program")
    File.write(@program, PROGRAM_SOURCE)
    File.write(File.join(directory, "helper.cr"), HELPER_SOURCE)
  end

  def cache_directory : String
    Crystal::CacheDir.instance.directory_for(@program)
  end

  def empty_the_cache : Nil
    FileUtils.rm_rf(cache_directory)
    File.delete?(@executable)
  end

  # Builds incrementally. Debug information is off: an executable with debug
  # information records the modification time of every object file, so two
  # builds from an empty cache would differ.
  def build(apply_value : Crystal::Compiler -> Nil) : BuiltProgram
    compiler = Crystal::Compiler.new
    compiler.incremental = true
    compiler.debug = Crystal::Debug::None
    compiler.n_threads = 2
    apply_value.call(compiler)
    compiler.compile(Crystal::Compiler::Source.new(@program, File.read(@program)), @executable)
    BuiltProgram.new(
      executable_digest: Digest::SHA256.new.file(@executable).hexfinal,
      output: Process.capture(@executable),
      object_modification_times: list_of_objects.to_h { |filename| {File.basename(filename), File.info(filename).modification_time} },
      kept_the_executable: compiler.@compilation_skipped || compiler.@link_skipped)
  end

  private def list_of_objects : Array(String)
    Dir.children(cache_directory).select(&.ends_with?(".o")).sort!.map { |child| File.join(cache_directory, child) }
  end
end

describe "Compiler with --incremental: build-shape settings and the cache identity" do
  LIST_OF_BUILD_SHAPE_SETTINGS.each do |setting|
    if setting.changes_the_output
      it "builds again, as an empty cache would, after #{setting.description} changes" do
        with_tempfile("shape_#{setting.description.gsub(/\W+/, "_")}") do |directory|
          shape_program = ShapeProgram.new(directory)

          clean_base = shape_program.build(setting.apply_base_value)
          shape_program.empty_the_cache
          clean_flipped = shape_program.build(setting.apply_flipped_value)
          the_setting_changes_this_program = clean_flipped.executable_digest != clean_base.executable_digest

          shape_program.empty_the_cache
          before_the_flip = shape_program.build(setting.apply_base_value)
          before_the_flip.executable_digest.should eq(clean_base.executable_digest)

          after_the_flip = shape_program.build(setting.apply_flipped_value)
          after_the_flip.output.should eq(clean_flipped.output)
          if the_setting_changes_this_program
            after_the_flip.kept_the_executable.should be_false
            after_the_flip.executable_digest.should_not eq(before_the_flip.executable_digest)
          else
            # On this target the setting leaves the program as it was (frame
            # pointers on arm64 macOS), so the executable in place is the right one.
            after_the_flip.executable_digest.should eq(clean_flipped.executable_digest)
          end

          after_the_flip_back = shape_program.build(setting.apply_base_value)
          after_the_flip_back.output.should eq(clean_base.output)
          if the_setting_changes_this_program
            after_the_flip_back.kept_the_executable.should be_false
            after_the_flip_back.executable_digest.should_not eq(after_the_flip.executable_digest)
          else
            after_the_flip_back.executable_digest.should eq(clean_base.executable_digest)
          end
        end
      end
    else
      it "reuses every object file after #{setting.description} changes" do
        with_tempfile("shape_#{setting.description.gsub(/\W+/, "_")}") do |directory|
          shape_program = ShapeProgram.new(directory)

          before_the_flip = shape_program.build(setting.apply_base_value)
          after_the_flip = shape_program.build(setting.apply_flipped_value)
          after_the_flip.kept_the_executable.should be_true
          after_the_flip.object_modification_times.should eq(before_the_flip.object_modification_times)
          after_the_flip.executable_digest.should eq(before_the_flip.executable_digest)
          after_the_flip.output.should eq(before_the_flip.output)
        end
      end
    end
  end
end
