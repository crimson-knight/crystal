require "../../spec_helper"

# Release builds are split on macOS and Linux hosts only.
{% skip_file unless flag?(:darwin) || (flag?(:linux) && !flag?(:android)) %}

private STRAIGHT_THROUGH_PROGRAM = <<-CRYSTAL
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

private STRAIGHT_THROUGH_PROGRAM_OUTPUT = "5\n2\n[\"rescued\", 4, \"rescued\", 8]\n"

# The settings of one release build of `directory/program.cr`.
private record ReleaseBuildShape,
  straight_through : Bool = false,
  checkpoints_inline : Bool = false,
  incremental : Bool = false,
  release_units : Int32 = 4,
  thread_limit : Int32 = 8

# Builds `directory/program.cr` with `--release` and *shape*, without debug
# information (so two builds of the same objects give the same executable),
# and returns the compiler.
private def build_release_program(directory, executable_name, shape = ReleaseBuildShape.new) : Crystal::Compiler
  program = File.join(directory, "program.cr")
  File.write(program, STRAIGHT_THROUGH_PROGRAM)

  compiler = Crystal::Compiler.new
  compiler.release!
  compiler.release_units = shape.release_units
  compiler.release_islands = false
  compiler.n_threads = shape.thread_limit
  compiler.debug = Crystal::Debug::None
  compiler.straight_through = shape.straight_through
  compiler.checkpoints_inline = shape.checkpoints_inline
  compiler.incremental = shape.incremental
  ENV["CRYSTAL_SPEC_COMPILER_FLAGS"]?.try { |flags| compiler.flags.concat(flags.split) }
  compiler.compile(Crystal::Compiler::Source.new(program, File.read(program)), executable_path(directory, executable_name))
  compiler
end

# Where the build named *label* writes its executable: a folder of its own,
# so that every executable has the same name. The linker signs an executable
# with its name, and two builds compared byte for byte must not differ there.
private def executable_path(directory, label) : String
  folder = File.join(directory, label)
  Dir.mkdir_p(folder)
  File.join(folder, "program")
end

# The name of the cache directory of `directory/program.cr`, under
# `Crystal::CacheDir#dir`, found without creating it.
private def program_cache_entry_name(directory) : String
  File.join(directory, "program.cr").lchop('/').gsub('/', '-')
end

private def program_cache_directory(directory) : String
  File.join(Crystal::CacheDir.instance.dir, program_cache_entry_name(directory))
end

# The throwaway directories this process left behind.
private def throwaway_directories_left : Array(String)
  Dir.children(Dir.tempdir).select(&.starts_with?("crystal-straight-through-#{Process.pid}-"))
end

# Every file in the cache directory of `directory/program.cr` with what a
# later build reads of it: the bytes of bitcode and object files, and the
# records without the stamps (size and modification time) of the object
# files they describe.
private def cache_contents(directory) : Hash(String, String)
  cache_directory = program_cache_directory(directory)
  Dir.children(cache_directory).reject(&.in?("compiler.lock")).to_h do |child|
    path = File.join(cache_directory, child)
    contents = File.read(path)
    if child.ends_with?(Crystal::PartitionObjectRecord::FILE_EXTENSION)
      record = Crystal::PartitionObjectRecord.from_json(contents)
      contents = {record.bitcode_hash, record.list_of_referenced_names, record.list_of_exports}.to_json
    elsif child.ends_with?(".hash")
      record = Crystal::CachedObjectRecord.from_json(contents)
      contents = {record.module_hash, record.list_of_object_stamps.map(&.byte_size)}.to_json
    end
    {child, contents}
  end
end

describe "Compiler#straight_through?" do
  it "builds the executable of a clean build, and reads and writes no file of the cache directory" do
    with_tempfile("straight_through_same_executable") do |directory|
      Dir.mkdir_p(directory)
      FileUtils.rm_rf(program_cache_directory(directory))
      build_release_program(directory, "clean")
      FileUtils.rm_rf(program_cache_directory(directory))

      compiler = build_release_program(directory, "straight", ReleaseBuildShape.new(straight_through: true))
      Dir.exists?(program_cache_directory(directory)).should be_false
      throwaway_directories_left.should be_empty
      summary = compiler.last_list_of_unit_summaries.find! { |unit| unit.partition_count > 0 }
      summary.partition_count.should eq(4)
      summary.reused_partition_count.should eq(0)

      File.read(executable_path(directory, "straight")).should eq(File.read(executable_path(directory, "clean")))
      Process.capture(executable_path(directory, "straight")).should eq(STRAIGHT_THROUGH_PROGRAM_OUTPUT)
    end
  end

  it "reuses nothing of a cache directory a build left before it, and leaves it as it was" do
    with_tempfile("straight_through_ignores_cache") do |directory|
      Dir.mkdir_p(directory)
      FileUtils.rm_rf(program_cache_directory(directory))
      build_release_program(directory, "clean")
      contents_before = cache_contents(directory)

      compiler = build_release_program(directory, "straight", ReleaseBuildShape.new(straight_through: true))
      compiler.last_list_of_unit_summaries.none?(&.reused_previous_compilation?).should be_true
      compiler.last_list_of_unit_summaries.sum(&.reused_partition_count).should eq(0)
      cache_contents(directory).should eq(contents_before)
      File.read(executable_path(directory, "straight")).should eq(File.read(executable_path(directory, "clean")))
    end
  end

  it "is followed by an incremental build that builds as a first build" do
    with_tempfile("straight_through_then_incremental") do |directory|
      Dir.mkdir_p(directory)
      FileUtils.rm_rf(program_cache_directory(directory))
      build_release_program(directory, "straight", ReleaseBuildShape.new(straight_through: true))

      compiler = build_release_program(directory, "incremental", ReleaseBuildShape.new(incremental: true))
      compiler.last_list_of_unit_summaries.none?(&.reused_previous_compilation?).should be_true
      compiler.last_list_of_unit_summaries.sum(&.reused_partition_count).should eq(0)
      Process.capture(executable_path(directory, "incremental")).should eq(STRAIGHT_THROUGH_PROGRAM_OUTPUT)
    end
  end

  it "builds the executable of a clean build at a thread limit of 1 and in one release unit" do
    with_tempfile("straight_through_boundaries") do |directory|
      Dir.mkdir_p(directory)
      {ReleaseBuildShape.new(thread_limit: 1), ReleaseBuildShape.new(release_units: 1)}.each_with_index do |shape, index|
        FileUtils.rm_rf(program_cache_directory(directory))
        build_release_program(directory, "clean#{index}", shape)
        FileUtils.rm_rf(program_cache_directory(directory))
        build_release_program(directory, "straight#{index}", shape.copy_with(straight_through: true))
        Dir.exists?(program_cache_directory(directory)).should be_false

        File.read(executable_path(directory, "straight#{index}")).should eq(File.read(executable_path(directory, "clean#{index}")))
        Process.capture(executable_path(directory, "straight#{index}")).should eq(STRAIGHT_THROUGH_PROGRAM_OUTPUT)
      end
      throwaway_directories_left.should be_empty
    end
  end

  it "builds in a cache directory nobody may write to" do
    with_tempfile("straight_through_read_only_cache") do |directory|
      Dir.mkdir_p(directory)
      cache_directory = program_cache_directory(directory)
      FileUtils.rm_rf(cache_directory)
      Dir.mkdir_p(cache_directory)
      File.chmod(cache_directory, 0o555)
      begin
        build_release_program(directory, "straight", ReleaseBuildShape.new(straight_through: true))
        Dir.children(cache_directory).should be_empty
        Process.capture(executable_path(directory, "straight")).should eq(STRAIGHT_THROUGH_PROGRAM_OUTPUT)
      ensure
        File.chmod(cache_directory, 0o755)
      end
    end
  end

  it "is part of the build identity" do
    compiler = Crystal::Compiler.new
    identity = compiler.build_shape_identity
    compiler.straight_through = true
    compiler.build_shape_identity.should_not eq(identity)
  end

  it "is a build that reads no cache, like --no-cache" do
    compiler = Crystal::Compiler.new
    compiler.no_cache?.should be_false
    compiler.straight_through = true
    compiler.no_cache?.should be_true
  end
end

describe "Compiler#checkpoints_inline?" do
  it "leaves the same cache files as the cache writes off the critical path" do
    with_tempfile("checkpoints_same_cache_files") do |directory|
      Dir.mkdir_p(directory)
      list_of_builds = {true, false}.map do |inline|
        FileUtils.rm_rf(program_cache_directory(directory))
        build_release_program(directory, "inline_#{inline}", ReleaseBuildShape.new(checkpoints_inline: inline))
        Process.capture(executable_path(directory, "inline_#{inline}")).should eq(STRAIGHT_THROUGH_PROGRAM_OUTPUT)
        cache_contents(directory)
      end
      list_of_builds[0].keys.count(&.ends_with?(Crystal::PartitionObjectRecord::FILE_EXTENSION)).should eq(4)
      list_of_builds[0].keys.count(&.ends_with?(".bc")).should eq(1)
      list_of_builds[0].keys.count(&.ends_with?(".hash")).should eq(1)
      list_of_builds[1].should eq(list_of_builds[0])
      File.read(executable_path(directory, "inline_false")).should eq(File.read(executable_path(directory, "inline_true")))
    end
  end

  it "keeps every partition of an unchanged program after cache writes off the critical path" do
    with_tempfile("checkpoints_reused") do |directory|
      Dir.mkdir_p(directory)
      FileUtils.rm_rf(program_cache_directory(directory))
      build_release_program(directory, "first")
      compiler = build_release_program(directory, "second")
      compiler.last_list_of_unit_summaries.all?(&.reused_previous_compilation?).should be_true
    end
  end

  it "reports the error of the inline cache writes when the cache directory cannot be written" do
    with_tempfile("checkpoints_read_only_cache") do |directory|
      Dir.mkdir_p(directory)
      cache_directory = program_cache_directory(directory)
      list_of_messages = {true, false}.map do |inline|
        FileUtils.rm_rf(cache_directory)
        Dir.mkdir_p(cache_directory)
        File.chmod(cache_directory, 0o555)
        begin
          expect_raises(File::Error) do
            build_release_program(directory, "inline_#{inline}", ReleaseBuildShape.new(checkpoints_inline: inline))
          end.message
        ensure
          File.chmod(cache_directory, 0o755)
        end
      end
      list_of_messages[1].should eq(list_of_messages[0])
    end
  end

  it "reports the error of the inline write of the bitcode file, and links no executable" do
    with_tempfile("checkpoints_bitcode_file_fails") do |directory|
      Dir.mkdir_p(directory)
      cache_directory = program_cache_directory(directory)
      list_of_messages = {true, false}.map do |inline|
        FileUtils.rm_rf(cache_directory)
        # A directory stands where the bitcode file is written.
        Dir.mkdir_p(File.join(cache_directory, "_main.o3.bc"))
        message = expect_raises(File::Error) do
          build_release_program(directory, "inline_#{inline}", ReleaseBuildShape.new(checkpoints_inline: inline))
        end.message
        File.exists?(executable_path(directory, "inline_#{inline}")).should be_false
        Dir.children(cache_directory).none?(&.ends_with?(".hash")).should be_true
        message
      end
      list_of_messages[1].should eq(list_of_messages[0])
    end
  end
end
