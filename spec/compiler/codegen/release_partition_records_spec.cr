require "../../spec_helper"
require "../../support/env"

# Release builds are split on macOS and Linux hosts only.
{% skip_file unless flag?(:darwin) || (flag?(:linux) && !flag?(:android)) %}

private PARTITION_RECORDS_PROGRAM = <<-CRYSTAL
  class Counter
    @@count = 0

    @[NoInline]
    def self.bump
      @@count += 1
    end

    def self.count
      @@count
    end
  end

  LOOKUP = {"alpha" => 1, "beta" => 2}

  def risky(number)
    raise ArgumentError.new("bad \#{number}") if number.odd?
    number * 2
  end

  5.times { Counter.bump }
  puts Counter.count, LOOKUP["beta"]
  puts (1..4).map { |number| risky(number) rescue "rescued" }.inspect
  CRYSTAL

private PARTITION_RECORDS_OUTPUT = "5\n2\n[\"rescued\", 4, \"rescued\", 8]\n"

# The edits of the edit matrix: each one changes *source* in another way.
private LIST_OF_EDITS = {
  "a body"          => ->(source : String) { source.sub("@@count += 1", "@@count += 1\n    @@count += 0") },
  "an added method" => ->(source : String) { source.sub("  def self.count\n", "  def self.added : Int32\n    @@count * 3\n  end\n\n  def self.count\n").sub("puts Counter.count,", "puts Counter.count, Counter.added,") },
  "a signature"     => ->(source : String) { source.sub("def risky(number)", "def risky(number, factor = 3)").sub("number * 2", "number * factor") },
}

# Builds `directory/program.cr` from *source* with `--release` in four
# partitions and no debug information, writing the whole-module bitcode when
# *module_bitcode* says so, incrementally when *incremental* says so, and
# returns the compiler. Every executable is
# written as `<label>/program`: the linker signs an executable with its file
# name, and executables compared byte for byte must not differ there.
private def build_partitioned_program(directory, label, source = PARTITION_RECORDS_PROGRAM, *, module_bitcode = false, incremental = false,
                                      configure : (Crystal::Compiler -> Nil)? = nil) : Crystal::Compiler
  program = File.join(directory, "program.cr")
  File.write(program, source)
  Dir.mkdir_p(File.join(directory, label))

  compiler = Crystal::Compiler.new
  compiler.release!
  compiler.release_units = 4
  compiler.release_islands = false
  compiler.n_threads = 8
  compiler.debug = Crystal::Debug::None
  compiler.release_module_bitcode = module_bitcode
  compiler.incremental = incremental
  configure.try &.call(compiler)
  ENV["CRYSTAL_SPEC_COMPILER_FLAGS"]?.try { |flags| compiler.flags.concat(flags.split) }
  compiler.compile(Crystal::Compiler::Source.new(program, source), executable_of(directory, label))
  compiler
end

private def executable_of(directory, label) : String
  File.join(directory, label, "program")
end

private def program_cache_directory(directory) : String
  Crystal::CacheDir.instance.directory_for(File.join(directory, "program.cr"))
end

# The bytes of the four partition objects of the last build.
private def partition_objects(directory) : Array(String)
  Array.new(4) { |index| File.read(File.join(program_cache_directory(directory), "_main.o3.p#{index}of4.o")) }
end

private def partition_object_modification_times(directory) : Array(Time)
  Array.new(4) { |index| File.info(File.join(program_cache_directory(directory), "_main.o3.p#{index}of4.o")).modification_time }
end

private def whole_module_cache_files(directory) : Array(String)
  {"_main.o3.bc", "_main.o3.hash"}.select { |name| File.exists?(File.join(program_cache_directory(directory), name)) }.to_a
end

private def cache_files_ending_with(directory, extension) : Array(String)
  Dir.children(program_cache_directory(directory)).select(&.ends_with?(extension))
end

private def partition_record_count(directory) : Int32
  Dir.children(program_cache_directory(directory)).count(&.ends_with?(Crystal::PartitionObjectRecord::FILE_EXTENSION))
end

private def unit_with_partitions(compiler) : Crystal::Compiler::ObjectStage::UnitSummary
  compiler.last_list_of_unit_summaries.find! { |unit| unit.original_name == "_main" }
end

describe "Compiler#release_module_bitcode?" do
  it "is on for CRYSTAL_RELEASE_MODULE_BC=1 only, and leaves the build identity as it is" do
    with_env("CRYSTAL_RELEASE_MODULE_BC": nil) { Crystal::Compiler.new.release_module_bitcode?.should be_false }
    {"", "0", "true", "yes", " 1"}.each do |value|
      with_env("CRYSTAL_RELEASE_MODULE_BC": value) { Crystal::Compiler.new.release_module_bitcode?.should be_false }
    end
    with_env("CRYSTAL_RELEASE_MODULE_BC": "1") { Crystal::Compiler.new.release_module_bitcode?.should be_true }

    identity = with_env("CRYSTAL_RELEASE_MODULE_BC": nil) { Crystal::Compiler.new.build_shape_identity }
    with_env("CRYSTAL_RELEASE_MODULE_BC": "1") { Crystal::Compiler.new.build_shape_identity.should eq(identity) }
  end

  it "keeps only partition records at two release units, the fewest that split, and keeps both on an unchanged rebuild" do
    with_tempfile("release_partition_records_two_units") do |directory|
      Dir.mkdir_p(directory)
      two_units = ->(compiler : Crystal::Compiler) { compiler.release_units = 2; nil }
      FileUtils.rm_rf(program_cache_directory(directory))
      first = build_partitioned_program(directory, "first", configure: two_units)
      whole_module_cache_files(directory).should be_empty
      partition_record_count(directory).should eq(2)
      unit_with_partitions(first).reused_partition_count.should eq(0)

      unchanged = build_partitioned_program(directory, "unchanged", configure: two_units)
      unit_with_partitions(unchanged).reused_partition_count.should eq(2)
      whole_module_cache_files(directory).should be_empty
      Process.capture(executable_of(directory, "unchanged")).should eq(PARTITION_RECORDS_OUTPUT)
    end
  end

  it "keeps the whole-module cache of a release unit that is not split into partitions, which keeps an unchanged unit" do
    {
      "one release unit"        => ->(compiler : Crystal::Compiler) { compiler.release_units = 1; nil },
      "--no-release-partitions" => ->(compiler : Crystal::Compiler) { compiler.release_partitions = false; nil },
    }.each do |shape_name, configure|
      with_tempfile("release_partition_records_whole_#{shape_name.gsub(/\W+/, "_")}") do |directory|
        Dir.mkdir_p(directory)
        FileUtils.rm_rf(program_cache_directory(directory))
        first = build_partitioned_program(directory, "first", configure: configure)
        cache_files_ending_with(directory, ".bc").should_not be_empty
        cache_files_ending_with(directory, ".hash").should_not be_empty
        first.last_list_of_unit_summaries.find! { |unit| unit.original_name == "_main" }.reused_previous_compilation?.should be_false

        unchanged = build_partitioned_program(directory, "unchanged", configure: configure)
        unchanged.last_list_of_unit_summaries.find! { |unit| unit.original_name == "_main" }.reused_previous_compilation?.should be_true
        Process.capture(executable_of(directory, "unchanged")).should eq(PARTITION_RECORDS_OUTPUT)
      end
    end
  end

  it "skips the link of an --incremental build whose edit kept every partition" do
    with_tempfile("release_partition_records_incremental_link") do |directory|
      Dir.mkdir_p(directory)
      # A comment reworded on its own line moves no line and changes no code.
      source = PARTITION_RECORDS_PROGRAM.sub("LOOKUP = ", "# The lookup table.\nLOOKUP = ")
      reworded_source = source.sub("# The lookup table.", "# The table the program looks names up in.")
      reworded_source.should_not eq(source)

      FileUtils.rm_rf(program_cache_directory(directory))
      build_partitioned_program(directory, "incremental", source, incremental: true)
      # The first build that reaches code generation after a clean
      # --incremental build renumbers what the clean build numbered fresh and
      # rebuilds most partitions; the build after it is the steady state.
      settling_source = source.sub("# The lookup table.", "# The table of lookups.")
      build_partitioned_program(directory, "incremental", settling_source, incremental: true)
      executable_info = File.info(executable_of(directory, "incremental"))
      object_times = partition_object_modification_times(directory)

      reworded = build_partitioned_program(directory, "incremental", reworded_source, incremental: true)
      reworded.compilation_skipped?.should be_false
      unit_with_partitions(reworded).reused_partition_count.should eq(4)
      reworded.link_skipped?.should be_true
      whole_module_cache_files(directory).should be_empty
      partition_object_modification_times(directory).should eq(object_times)
      File.info(executable_of(directory, "incremental")).modification_time.should eq(executable_info.modification_time)
      Process.capture(executable_of(directory, "incremental")).should eq(PARTITION_RECORDS_OUTPUT)
    end
  end

  it "keeps only the partition records of a partitioned release unit, and every partition of an unchanged program" do
    with_tempfile("release_partition_records_only") do |directory|
      Dir.mkdir_p(directory)
      FileUtils.rm_rf(program_cache_directory(directory))
      first = build_partitioned_program(directory, "first")
      whole_module_cache_files(directory).should be_empty
      partition_record_count(directory).should eq(4)
      unit_with_partitions(first).reused_partition_count.should eq(0)
      first_times = partition_object_modification_times(directory)

      second = build_partitioned_program(directory, "second")
      unit_with_partitions(second).reused_partition_count.should eq(4)
      partition_object_modification_times(directory).should eq(first_times)
      File.read(executable_of(directory, "second")).should eq(File.read(executable_of(directory, "first")))
      Process.capture(executable_of(directory, "second")).should eq(PARTITION_RECORDS_OUTPUT)
    end
  end

  it "builds the objects of the whole-module cache, which keeps the unit of an unchanged program" do
    with_tempfile("release_partition_records_module_bitcode") do |directory|
      Dir.mkdir_p(directory)
      FileUtils.rm_rf(program_cache_directory(directory))
      build_partitioned_program(directory, "records")
      records_objects = partition_objects(directory)

      FileUtils.rm_rf(program_cache_directory(directory))
      build_partitioned_program(directory, "module", module_bitcode: true)
      whole_module_cache_files(directory).should eq(["_main.o3.bc", "_main.o3.hash"])
      partition_objects(directory).should eq(records_objects)
      File.read(executable_of(directory, "module")).should eq(File.read(executable_of(directory, "records")))

      unchanged = build_partitioned_program(directory, "module_again", module_bitcode: true)
      unit_with_partitions(unchanged).reused_previous_compilation?.should be_true

      # A build without the whole-module cache after one with it deletes it,
      # and keeps every partition.
      records_again = build_partitioned_program(directory, "records_again")
      whole_module_cache_files(directory).should be_empty
      unit_with_partitions(records_again).reused_partition_count.should eq(4)
      partition_objects(directory).should eq(records_objects)
    end
  end

  it "keeps only partition records in an --incremental build too, and after a comment edit rebuilds the changed partitions into the objects of a clean build" do
    with_tempfile("release_partition_records_incremental") do |directory|
      Dir.mkdir_p(directory)
      # A comment at the end of a line still changes the bitcode of the
      # module, so the unit is compiled again.
      commented_source = PARTITION_RECORDS_PROGRAM.sub("5.times { Counter.bump }", "5.times { Counter.bump } # bumped five times")
      commented_source.should_not eq(PARTITION_RECORDS_PROGRAM)

      FileUtils.rm_rf(program_cache_directory(directory))
      build_partitioned_program(directory, "clean", commented_source, incremental: true)
      clean_objects = partition_objects(directory)

      FileUtils.rm_rf(program_cache_directory(directory))
      build_partitioned_program(directory, "incremental", incremental: true)
      whole_module_cache_files(directory).should be_empty
      partition_record_count(directory).should eq(4)

      commented = build_partitioned_program(directory, "incremental", commented_source, incremental: true)
      commented.compilation_skipped?.should be_false
      whole_module_cache_files(directory).should be_empty
      reused_partition_count = unit_with_partitions(commented).reused_partition_count
      reused_partition_count.should be > 0
      reused_partition_count.should be < 4
      # A rebuilt partition is a new object, so the program is linked again.
      commented.link_skipped?.should be_false
      {% if flag?(:darwin) %}
        partition_objects(directory).should eq(clean_objects)
        File.read(executable_of(directory, "incremental")).should eq(File.read(executable_of(directory, "clean")))
      {% end %}
      # On Linux one rebuilt partition object differs from the clean build's
      # in a few bytes, with or without CRYSTAL_RELEASE_MODULE_BC=1 (older
      # behavior of --incremental, crimson-knight/crystal#411); there the
      # program must print what the clean build prints.
      Process.capture(executable_of(directory, "incremental")).should eq(Process.capture(executable_of(directory, "clean")))
      Process.capture(executable_of(directory, "incremental")).should eq(PARTITION_RECORDS_OUTPUT)
    end
  end

  LIST_OF_EDITS.each do |edit_name, edit|
    it "builds the objects of a clean build after an edit of #{edit_name}" do
      with_tempfile("release_partition_records_edit_#{edit_name.gsub(/\W+/, "_")}") do |directory|
        Dir.mkdir_p(directory)
        edited_source = edit.call(PARTITION_RECORDS_PROGRAM)
        edited_source.should_not eq(PARTITION_RECORDS_PROGRAM)

        FileUtils.rm_rf(program_cache_directory(directory))
        build_partitioned_program(directory, "clean", edited_source)
        clean_objects = partition_objects(directory)
        clean_output = Process.capture(executable_of(directory, "clean"))

        FileUtils.rm_rf(program_cache_directory(directory))
        build_partitioned_program(directory, "before")
        edited = build_partitioned_program(directory, "edited", edited_source)
        unit_with_partitions(edited).reused_partition_count.should be < 4
        partition_objects(directory).should eq(clean_objects)
        File.read(executable_of(directory, "edited")).should eq(File.read(executable_of(directory, "clean")))
        Process.capture(executable_of(directory, "edited")).should eq(clean_output)
      end
    end
  end
end

describe "Compiler release partition workers" do
  it "builds the same objects and executable on threads of their own as on fibers of the default context (CRYSTAL_RELEASE_PARTITION_FIBERS=1)" do
    with_tempfile("release_partition_workers_threads") do |directory|
      Dir.mkdir_p(directory)
      FileUtils.rm_rf(program_cache_directory(directory))
      threads = with_env("CRYSTAL_RELEASE_PARTITION_FIBERS": nil) { build_partitioned_program(directory, "threads") }
      unit_with_partitions(threads).partition_count.should eq(4)
      threads_objects = partition_objects(directory)

      FileUtils.rm_rf(program_cache_directory(directory))
      fibers = with_env("CRYSTAL_RELEASE_PARTITION_FIBERS": "1") { build_partitioned_program(directory, "fibers") }
      unit_with_partitions(fibers).partition_count.should eq(4)
      partition_objects(directory).should eq(threads_objects)
      File.read(executable_of(directory, "fibers")).should eq(File.read(executable_of(directory, "threads")))
      Process.capture(executable_of(directory, "threads")).should eq(PARTITION_RECORDS_OUTPUT)
    end
  end
end
