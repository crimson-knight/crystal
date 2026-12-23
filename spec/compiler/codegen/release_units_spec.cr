require "../../spec_helper"

# Release builds are split on macOS and Linux hosts only.
{% skip_file unless flag?(:darwin) || (flag?(:linux) && !flag?(:android)) %}

private RELEASE_UNITS_PROGRAM = <<-CRYSTAL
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

  LOOKUP = {"alpha" => 1, "beta" => BETA}

  def risky(number)
    raise ArgumentError.new("bad \#{number}") if number.odd?
    number * 2
  end

  5.times { Counter.bump }
  puts Counter.count, LOOKUP["beta"]
  puts (1..4).map { |number| risky(number) rescue "rescued" }.inspect
  CRYSTAL

private def compile_release_units_program(directory, release_units, executable_name, beta = 2, link_flags : String? = nil)
  program = File.join(directory, "program.cr")
  File.write(program, "BETA = #{beta}\n#{RELEASE_UNITS_PROGRAM}")
  executable = File.join(directory, executable_name)

  compiler = Crystal::Compiler.new
  compiler.release!
  compiler.release_units = release_units
  # These specs compare the part split with a single object; the island
  # and the partitions have specs of their own.
  compiler.release_islands = false
  compiler.release_partitions = false
  compiler.n_threads = 8
  compiler.link_flags = link_flags if link_flags
  ENV["CRYSTAL_SPEC_COMPILER_FLAGS"]?.try { |flags| compiler.flags.concat(flags.split) }
  result = compiler.compile(Crystal::Compiler::Source.new(program, File.read(program)), executable)
  {executable, result}
end

# The part objects of the release build of `directory/program.cr` in the compiler cache.
private def release_part_objects(directory)
  cache_directory = Crystal::CacheDir.instance.directory_for(File.join(directory, "program.cr"))
  Dir.children(cache_directory).select(&.matches?(/\A_main\.o3\.p\d+of\d+\.o\z/)).sort
end

# A program whose release build has an island (see `Compiler#release_islands?`):
# it runs the Mica Regex and YAML engines and the pure BigNum engine.
private ISLAND_PROGRAM = <<-CRYSTAL
  require "yaml"
  require "big"

  text = "alpha=1, beta=22, gamma=333"
  puts text.scan(/([a-z]+)=([0-9]+)/).map { |match| "\#{match[1]}:\#{match[2]}" }.join(" ")
  puts text.sub(/b(e+)ta/) { |word| word.upcase }
  document = YAML.parse("list:\n  - 1\n  - two\nname: island\n")
  puts document["list"].as_a.size, document["name"].as_s
  puts({"key" => [1, 2]}.to_yaml)
  puts (BigInt.new(2) ** 100 * BigInt.new("123456789")).to_s
  puts BigInt.new("987654321987654321") // 12345
  CRYSTAL

private ISLAND_PROGRAM_OUTPUT = <<-OUTPUT
  alpha:1 beta:22 gamma:333
  alpha=1, BETA=22, gamma=333
  2
  island
  ---
  key:
  - 1
  - 2
  156500072678099869064174771821728497664
  80004400323017
  OUTPUT

# Code that the island and the program module share across the boundary:
# class variables, a mutable constant, string literals, thread-local
# storage, blocks and an exception raised in the island.
private ISLAND_BOUNDARY_PROGRAM = <<-'CRYSTAL'
  module Crystal::Mica::BoundaryProbe
    @@counter = 0
    TABLE = [1, 2, 3]
    @[ThreadLocal]
    @@thread_counter = 5

    def self.bump
      @@counter += 1
    end

    def self.counter
      @@counter
    end

    def self.grow_table
      TABLE << TABLE.size + 1
    end

    def self.table_id
      TABLE.object_id
    end

    def self.literal
      "island-literal"
    end

    @[NoInline]
    def self.raise_above_two(number)
      raise ArgumentError.new("too big: #{number}") if number > 2
      number
    end

    def self.next_thread_counter
      @@thread_counter += 1
    end

    def self.call_back(&block : -> Int32)
      block.call
    end

    def self.hit_program_side
      ProgramSide.hit
    end
  end

  class ProgramSide
    @@hits = 0

    def self.hit
      @@hits += 1
    end

    def self.hits
      @@hits
    end
  end

  3.times { Crystal::Mica::BoundaryProbe.bump }
  puts Crystal::Mica::BoundaryProbe.counter
  Crystal::Mica::BoundaryProbe.grow_table
  puts Crystal::Mica::BoundaryProbe::TABLE.inspect
  puts Crystal::Mica::BoundaryProbe::TABLE.object_id == Crystal::Mica::BoundaryProbe.table_id
  puts Crystal::Mica::BoundaryProbe.literal.object_id == "island-literal".object_id
  puts Crystal::Mica::BoundaryProbe.next_thread_counter, Crystal::Mica::BoundaryProbe.next_thread_counter
  Crystal::Mica::BoundaryProbe.hit_program_side
  ProgramSide.hit
  puts ProgramSide.hits
  puts Crystal::Mica::BoundaryProbe.call_back { ProgramSide.hits * 10 }
  begin
    Crystal::Mica::BoundaryProbe.raise_above_two(3)
  rescue error
    puts error.message
    puts error.backtrace.any?(&.includes?("raise_above_two"))
  end
  begin
    Regex.new("(unclosed")
  rescue error
    puts error.class
  end
  begin
    YAML.parse("a: [1, 2")
  rescue error
    puts error.class
  end
  CRYSTAL

private ISLAND_BOUNDARY_PROGRAM_OUTPUT = "3\n[1, 2, 3, 4]\ntrue\ntrue\n6\n7\n2\n20\ntoo big: 3\ntrue\nArgumentError\nYAML::ParseException\n"

private def compile_island_program(directory, executable_name, *, release_islands, source = ISLAND_PROGRAM, prelude = "prelude")
  program = File.join(directory, "program.cr")
  File.write(program, source)
  executable = File.join(directory, executable_name)

  compiler = Crystal::Compiler.new
  compiler.release!
  compiler.release_units = 4
  compiler.release_islands = release_islands
  compiler.release_partitions = false
  compiler.prelude = prelude
  compiler.n_threads = 8
  ENV["CRYSTAL_SPEC_COMPILER_FLAGS"]?.try { |flags| compiler.flags.concat(flags.split) }
  compiler.compile(Crystal::Compiler::Source.new(program, File.read(program)), executable)
  executable
end

# Whether the release build of `directory/program.cr` left an island object in the compiler cache.
private def island_object?(directory) : Bool
  cache_directory = Crystal::CacheDir.instance.directory_for(File.join(directory, "program.cr"))
  File.exists?(File.join(cache_directory, "_main.o3.island.o"))
end

# When the release build of `directory/program.cr` last wrote its island object.
private def island_object_modification_time(directory) : Time
  cache_directory = Crystal::CacheDir.instance.directory_for(File.join(directory, "program.cr"))
  File.info(File.join(cache_directory, "_main.o3.island.o")).modification_time
end

# Builds `directory/program.cr` from *source* with `--release` in four parts,
# partitioned before optimizing or (with `release_partitions: false`)
# optimized as one module without an island, with the debug information
# *debug* asks for.
private def compile_partition_program(directory, executable_name, source, *, release_partitions = true, prelude = "prelude", debug = Crystal::Debug::Default, dsymutil : Bool = false, workers = nil)
  program = File.join(directory, "program.cr")
  File.write(program, source)
  executable = File.join(directory, executable_name)

  compiler = Crystal::Compiler.new
  compiler.release!
  compiler.release_units = 4
  compiler.release_partitions = release_partitions
  compiler.release_partition_workers = workers
  compiler.release_islands = false
  compiler.prelude = prelude
  compiler.debug = debug
  compiler.dsymutil = dsymutil
  compiler.n_threads = 8
  ENV["CRYSTAL_SPEC_COMPILER_FLAGS"]?.try { |flags| compiler.flags.concat(flags.split) }
  compiler.compile(Crystal::Compiler::Source.new(program, File.read(program)), executable)
  executable
end

# The cache directory of the build of `directory/program.cr`.
private def program_cache_directory(directory) : String
  Crystal::CacheDir.instance.directory_for(File.join(directory, "program.cr"))
end

# When the release build of `directory/program.cr` last wrote each of its
# four part objects.
private def part_object_modification_times(directory) : Array(Time)
  Array.new(4) do |index|
    File.info(File.join(program_cache_directory(directory), "_main.o3.p#{index}of4.o")).modification_time
  end
end

# The partition records of the release build of `directory/program.cr`.
private def partition_record_filenames(directory) : Array(String)
  cache_directory = program_cache_directory(directory)
  Dir.children(cache_directory).select(&.matches?(/\A_main\.o3\.p\d+of4\.partition\z/)).sort.map { |child| File.join(cache_directory, child) }
end

# The partition (by index) whose object defines each function of the
# release build of `directory/program.cr`, keyed by the function's name up
# to its first `:` or `<` after the namespace (`Aaaa::work`). A function
# defined in more than one object has the smallest index.
private def defining_partitions(nm, directory) : Hash(String, Int32)
  part_of = {} of String => Int32
  4.times do |index|
    object = File.join(program_cache_directory(directory), "_main.o3.p#{index}of4.o")
    function_symbol_names(nm, object).each do |name|
      if match = name.match(/([A-Z]\w*::\w+)/)
        part_of[match[1]] ||= index
      end
    end
  end
  part_of
end

private def expected_release_units_output(beta = 2)
  "5\n#{beta}\n[\"rescued\", 4, \"rescued\", 8]\n"
end

# On macOS the linker leaves the promoted private symbols out; on Linux the
# compiler removes them with objcopy, when it is installed.
private def private_symbols_are_removed? : Bool
  {% if flag?(:darwin) %}
    true
  {% else %}
    {"objcopy", "llvm-objcopy"}.any? { |tool| Process.find_executable(tool) }
  {% end %}
end

# The Crystal functions of the executable's code section, in address order.
private def function_names_by_address(nm, executable)
  Process.capture([nm, "-n", executable]).lines.compact_map do |line|
    fields = line.chomp.split(3)
    next unless fields.size == 3

    _, kind, name = fields
    name if kind.in?("T", "t") && (name.includes?("::") || name.includes?("#"))
  end.uniq
end

private def symbol_names(nm, executable)
  Process.capture([nm, executable]).lines.map { |line| line.split(' ', 3).last.chomp }
end

# Builds the program of `directory` as one object and as four parts, linked
# with *link_flags*, and expects the functions both executables share to be
# in the same address order.
private def expect_parts_in_single_object_order(nm, directory, *, link_flags : String?)
  single_executable, _ = compile_release_units_program(directory, 1, "single", link_flags: link_flags)
  parts_executable, _ = compile_release_units_program(directory, 4, "parts", link_flags: link_flags)

  single_order = function_names_by_address(nm, single_executable)
  parts_order = function_names_by_address(nm, parts_executable)
  list_of_shared_names = single_order & parts_order
  list_of_shared_names.size.should be > 100
  (parts_order & list_of_shared_names).should eq(list_of_shared_names)
end

# The names of the functions (text symbols, `T` or `t`) in an executable.
private def function_symbol_names(nm, executable)
  Process.capture([nm, executable]).lines.compact_map do |line|
    if match = line.chomp.match(/^\S*\s+[Tt]\s+(.+)$/)
      match[1]
    end
  end
end

describe "Compiler#release_units" do
  it "defaults to the count for the cores the compiler may use, under the thread limit, and keeps a count that is given" do
    compiler = Crystal::Compiler.new
    compiler.n_threads = 24
    compiler.machine_cores = Crystal::MachineCores.new(fast_core_count: 4, core_count: 10)
    compiler.release_units.should eq(8)
    compiler.release_units_follow_machine?.should be_true

    compiler.machine_cores = Crystal::MachineCores.new(fast_core_count: 16, core_count: 24)
    compiler.release_units.should eq(16)
    compiler.n_threads = 4
    compiler.release_units.should eq(8)

    compiler.release_units = 5
    compiler.release_units.should eq(5)
    compiler.release_units_follow_machine?.should be_false
    compiler.n_threads = 24
    compiler.machine_cores = Crystal::MachineCores.new(fast_core_count: 1, core_count: 1)
    compiler.release_units.should eq(5)
  end

  it "says in --stats where the count came from and the thread limit" do
    compiler = Crystal::Compiler.new
    compiler.n_threads = 24
    compiler.machine_cores = Crystal::MachineCores.new(fast_core_count: 16, core_count: 24)
    compiler.release_units_explanation(16).should eq("16 partitions from this machine (16 fast of 24 cores); at most 24 threads (--threads, CRYSTAL_BUILD_THREADS)")

    compiler.n_threads = 4
    compiler.release_units_explanation(8).should eq("8 partitions from this machine (16 fast of 24 cores, fewer for the thread limit); at most 4 threads (--threads, CRYSTAL_BUILD_THREADS)")

    compiler.release_units = 8
    compiler.release_units_explanation(8).should eq("8 partitions as given (--release-units); at most 4 threads (--threads, CRYSTAL_BUILD_THREADS)")
  end

  it "builds a release program from parts that behaves like the single-object build" do
    needs_module_splitting
    with_tempfile("release_units") do |directory|
      Dir.mkdir_p(directory)
      single_executable, _ = compile_release_units_program(directory, 1, "single")
      release_part_objects(directory).should be_empty
      parts_executable, _ = compile_release_units_program(directory, 4, "parts")
      release_part_objects(directory).should eq(%w[_main.o3.p0of4.o _main.o3.p1of4.o _main.o3.p2of4.o _main.o3.p3of4.o])

      Process.capture(single_executable).should eq(expected_release_units_output)
      Process.capture(parts_executable).should eq(expected_release_units_output)
    end
  end

  it "uses at most --threads parts" do
    needs_module_splitting
    with_tempfile("release_units_threads") do |directory|
      Dir.mkdir_p(directory)
      program = File.join(directory, "program.cr")
      File.write(program, "BETA = 2\n#{RELEASE_UNITS_PROGRAM}")
      compiler = Crystal::Compiler.new
      compiler.release!
      compiler.release_units = 8
      compiler.release_partitions = false
      compiler.n_threads = 2
      compiler.compile(Crystal::Compiler::Source.new(program, File.read(program)), File.join(directory, "two_threads"))

      release_part_objects(directory).should eq(%w[_main.o3.p0of2.o _main.o3.p1of2.o])
      Process.capture(File.join(directory, "two_threads")).should eq(expected_release_units_output)
    end
  end

  it "rebuilds an unchanged program and a program whose part count changed" do
    needs_module_splitting
    with_tempfile("release_units_rebuild") do |directory|
      Dir.mkdir_p(directory)
      compile_release_units_program(directory, 3, "first")
      unchanged_executable, _ = compile_release_units_program(directory, 3, "unchanged")
      more_parts_executable, _ = compile_release_units_program(directory, 5, "more_parts")

      Process.capture(unchanged_executable).should eq(expected_release_units_output)
      Process.capture(more_parts_executable).should eq(expected_release_units_output)
      release_part_objects(directory).should eq(%w[_main.o3.p0of5.o _main.o3.p1of5.o _main.o3.p2of5.o _main.o3.p3of5.o _main.o3.p4of5.o])
    end
  end

  it "never links the parts of an older program after an interrupted change of part count" do
    needs_module_splitting
    with_tempfile("release_units_interrupted") do |directory|
      Dir.mkdir_p(directory)
      compile_release_units_program(directory, 4, "old_program", beta: 2)
      compile_release_units_program(directory, 3, "new_program", beta: 7)
      release_part_objects(directory).should eq(%w[_main.o3.p0of3.o _main.o3.p1of3.o _main.o3.p2of3.o])

      # A build of the new program with 4 parts that stopped right after it
      # recorded its flags, before it replaced any object.
      cache_directory = Crystal::CacheDir.instance.directory_for(File.join(directory, "program.cr"))
      flags_file = File.join(cache_directory, "bc_flags.o3")
      File.write(flags_file, File.read(flags_file).sub("|parts=3", "|parts=4"))

      retried_executable, _ = compile_release_units_program(directory, 4, "retried", beta: 7)
      Process.capture(retried_executable).should eq(expected_release_units_output(7))
    end
  end

  it "lists the same symbols as the single-object build, without the promoted private ones" do
    nm = Process.find_executable("nm")
    pending! "nm is not installed" unless nm

    with_tempfile("release_units_symbols") do |directory|
      Dir.mkdir_p(directory)
      single_executable, _ = compile_release_units_program(directory, 1, "single")
      parts_executable, _ = compile_release_units_program(directory, 4, "parts")

      single_symbols = symbol_names(nm, single_executable)
      parts_symbols = symbol_names(nm, parts_executable)

      list_of_private_symbols = parts_symbols.select(&.includes?("__crystal_private."))
      list_of_private_symbols.should be_empty if private_symbols_are_removed?
      list_of_crystal_method_symbols = single_symbols.select(&.includes?("Counter::bump"))
      list_of_crystal_method_symbols.should_not be_empty
      (list_of_crystal_method_symbols - parts_symbols).should be_empty

      # Only functions are compared by count. The single-object build keeps
      # local data symbols (`$Slice:N` literals, constant tables such as
      # Mica's encoding tables) that the parted build promotes to
      # `__crystal_private.` names and then strips, so data symbols differ by
      # an amount that depends on how much constant data the standard library
      # carries, not on what the parts link.
      list_of_single_functions = function_symbol_names(nm, single_executable)
      list_of_parts_functions = function_symbol_names(nm, parts_executable).reject(&.includes?("__crystal_private."))
      list_of_parts_functions.size.should be_close(list_of_single_functions.size, list_of_single_functions.size // 10)
    end
  end

  it "lays out the functions in the order of the single-object build" do
    nm = Process.find_executable("nm")
    pending! "nm is not installed" unless nm

    with_tempfile("release_units_order") do |directory|
      Dir.mkdir_p(directory)
      expect_parts_in_single_object_order(nm, directory, link_flags: nil)
    end
  end

  # Each ELF linker lays input sections out in its own way (see
  # `Compiler#keep_text_section_prefixes`): the order must hold with every one
  # that is installed, not only with the one the compiler picks here.
  {% if flag?(:linux) && !flag?(:android) %}
    { {"lld", "ld.lld"}, {"mold", "mold"}, {"bfd", "ld.bfd"} }.each do |linker_name, linker_executable|
      it "lays out the functions in the order of the single-object build when #{linker_name} links" do
        nm = Process.find_executable("nm")
        pending! "nm is not installed" unless nm
        pending! "#{linker_executable} is not installed" unless Process.find_executable(linker_executable)

        with_tempfile("release_units_order_#{linker_name}") do |directory|
          Dir.mkdir_p(directory)
          expect_parts_in_single_object_order(nm, directory, link_flags: "-fuse-ld=#{linker_name}")
        end
      end
    end
  {% end %}
end

describe "Compiler#release_islands?" do
  it "is on by default" do
    Crystal::Compiler.new.release_islands?.should be_true
  end

  it "builds a program that uses Regex, YAML and BigInt that behaves the same with and without the island" do
    needs_module_splitting
    with_tempfile("release_islands") do |directory|
      Dir.mkdir_p(directory)
      islands_executable = compile_island_program(directory, "islands", release_islands: true)
      island_object?(directory).should be_true
      release_part_objects(directory).should eq(%w[_main.o3.p0of4.o _main.o3.p1of4.o _main.o3.p2of4.o _main.o3.p3of4.o])
      whole_executable = compile_island_program(directory, "whole", release_islands: false)
      island_object?(directory).should be_false

      Process.capture(islands_executable).should eq("#{ISLAND_PROGRAM_OUTPUT}\n")
      Process.capture(whole_executable).should eq("#{ISLAND_PROGRAM_OUTPUT}\n")
    end
  end

  it "shares class variables, constants, literals, thread locals, blocks and exceptions across the island boundary" do
    needs_module_splitting
    with_tempfile("release_islands_boundary") do |directory|
      Dir.mkdir_p(directory)
      source = "require \"yaml\"\n#{ISLAND_BOUNDARY_PROGRAM}"
      islands_executable = compile_island_program(directory, "islands", release_islands: true, source: source)
      island_object?(directory).should be_true
      whole_executable = compile_island_program(directory, "whole", release_islands: false, source: source)
      island_object?(directory).should be_false
      islands_again_executable = compile_island_program(directory, "islands_again", release_islands: true, source: source)
      island_object?(directory).should be_true

      Process.capture(islands_executable).should eq(ISLAND_BOUNDARY_PROGRAM_OUTPUT)
      Process.capture(whole_executable).should eq(ISLAND_BOUNDARY_PROGRAM_OUTPUT)
      Process.capture(islands_again_executable).should eq(ISLAND_BOUNDARY_PROGRAM_OUTPUT)
    end
  end

  it "reuses the island object of an unchanged program" do
    needs_module_splitting
    with_tempfile("release_islands_rebuild") do |directory|
      Dir.mkdir_p(directory)
      compile_island_program(directory, "first", release_islands: true)
      first_build_time = island_object_modification_time(directory)
      unchanged_executable = compile_island_program(directory, "unchanged", release_islands: true)

      island_object_modification_time(directory).should eq(first_build_time)
      Process.capture(unchanged_executable).should eq("#{ISLAND_PROGRAM_OUTPUT}\n")
    end
  end

  it "links and runs a program without island functions" do
    needs_module_splitting
    with_tempfile("release_islands_none") do |directory|
      Dir.mkdir_p(directory)
      # Every program of the standard prelude calls some Mica code, so this
      # one has none.
      executable = compile_island_program(directory, "plain", release_islands: true, source: <<-CRYSTAL, prelude: "empty")
        lib LibC
          fun putchar(character : Int32) : Int32
        end

        fun main(argc : Int32, argv : UInt8**) : Int32
          LibC.putchar(54)
          LibC.putchar(10)
          0
        end
        CRYSTAL

      island_object?(directory).should be_false
      release_part_objects(directory).should_not be_empty
      Process.capture(executable).should eq("6\n")
    end
  end

  it "defines about the Crystal functions of the whole-module build, under the same names" do
    nm = Process.find_executable("nm")
    pending! "nm is not installed" unless nm

    with_tempfile("release_islands_symbols") do |directory|
      Dir.mkdir_p(directory)
      islands_executable = compile_island_program(directory, "islands", release_islands: true)
      whole_executable = compile_island_program(directory, "whole", release_islands: false)

      list_of_islands_functions = function_symbol_names(nm, islands_executable).select { |name| name.includes?("::") || name.includes?("#") }
      list_of_whole_functions = function_symbol_names(nm, whole_executable).select { |name| name.includes?("::") || name.includes?("#") }
      list_of_islands_functions.any?(&.includes?("Crystal::Mica::Regex::")).should be_true
      # The boundary keeps some small functions from being inlined and
      # removed on both sides, so the island build defines a few more; only
      # a few functions of the whole-module build are inlined away instead.
      (list_of_whole_functions - list_of_islands_functions).size.should be <= list_of_whole_functions.size // 20
      list_of_islands_functions.size.should be <= list_of_whole_functions.size * 13 // 10
    end
  end
end

# A program whose functions live in namespaces that sort far apart, so that
# a four-part split puts them in different partitions: they share a class
# variable, a constant initialized once, string literals, symbols, a class,
# and an exception raised in one partition and rescued by class in another.
# The main program reaches them through procs only: a function that only
# the main program calls would be kept in the main program's partition.
private IDENTITY_PROGRAM = <<-CRYSTAL
  class Counter
    @@count = 0
    class_getter list_of_literals = [] of String
    class_getter list_of_symbols = [] of Symbol
    def self.bump : Int32
      @@count += 1
    end

    def self.count : Int32
      @@count
    end
  end

  class SideEffects
    class_property count = 0
  end
  LAZY = begin
    SideEffects.count += 1
    [1, 2, 3].map { |x| x * ARGV.size.succ }
  end

  class ProbeError < Exception
  end

  def small_add(a : Int32, b : Int32) : Int32
    a + b
  end

  def tiny_flag(x : Int32) : Bool
    x > 2
  end

  module Aaaa
    @[NoInline]
    def self.literal : String
      "shared literal"
    end

    @[NoInline]
    def self.work : Int32
      Counter.bump
      Counter.list_of_literals << "shared literal"
      Counter.list_of_symbols << :shared_symbol
      LAZY.sum + small_add(1, 2) + raise_probe(0)
    end

    @[NoInline]
    def self.adder_proc
      ->small_add(Int32, Int32)
    end

    @[NoInline]
    def self.raise_probe(x : Int32) : Int32
      raise ProbeError.new("probe \#{x}") if tiny_flag(x)
      x
    end

    @[NoInline]
    def self.symbol : Symbol
      :shared_symbol
    end

    @[NoInline]
    def self.klass : Class
      Counter
    end
  end

  module Mmmm
    @[NoInline]
    def self.work : Int32
      Counter.bump
      Counter.list_of_literals << "shared literal"
      Counter.list_of_symbols << :shared_symbol
      LAZY.sum + small_add(3, 4)
    end

    @[NoInline]
    def self.literal : String
      "shared literal"
    end
  end

  module Zzzz
    @[NoInline]
    def self.literal : String
      "shared literal"
    end

    @[NoInline]
    def self.work : Int32
      Counter.bump
      Counter.list_of_literals << "shared literal"
      Counter.list_of_symbols << :shared_symbol
      LAZY.sum + small_add(5, 6)
    end

    @[NoInline]
    def self.adder_proc
      ->small_add(Int32, Int32)
    end

    @[NoInline]
    def self.catch_probe(x : Int32) : String
      Aaaa.raise_probe(x).to_s
    rescue ex : ProbeError
      "caught \#{ex.class.name}: \#{ex.message}"
    end

    @[NoInline]
    def self.symbol : Symbol
      :shared_symbol
    end

    @[NoInline]
    def self.klass : Class
      Counter
    end
  end

  # Each probe function is called both by the main program and by a proc's
  # function: called from two clusters, it is a root of its own, placed by
  # its name.
  list_of_work = [->Aaaa.work, ->Mmmm.work, ->Zzzz.work]
  list_of_literals = [->Aaaa.literal, ->Mmmm.literal, ->Zzzz.literal]
  list_of_adders = [->Aaaa.adder_proc, ->Zzzz.adder_proc]
  list_of_symbols = [->Aaaa.symbol, ->Zzzz.symbol]
  list_of_classes = [->Aaaa.klass, ->Zzzz.klass]
  catch_probe = ->Zzzz.catch_probe(Int32)
  puts Aaaa.work + Mmmm.work + Zzzz.work
  puts list_of_work.sum(&.call)
  puts "count=\#{Counter.count} side_effects=\#{SideEffects.count}"
  puts "work_literals_same=\#{Counter.list_of_literals.all?(&.same?(Counter.list_of_literals.first))} work_symbols_same=\#{Counter.list_of_symbols.uniq.size == 1}"
  puts "same_literal_a_z=\#{Aaaa.literal.same?(list_of_literals[2].call) && list_of_literals[0].call.same?(Zzzz.literal)} a_m=\#{Aaaa.literal.same?(list_of_literals[1].call) && list_of_literals[0].call.same?(Mmmm.literal)}"
  puts "proc_call=\#{Aaaa.adder_proc.call(2, 3)} \#{list_of_adders[1].call.call(4, 5)} \#{list_of_adders[0].call.call(6, 7)} \#{Zzzz.adder_proc.call(8, 9)}"
  puts Zzzz.catch_probe(1)
  puts catch_probe.call(5)
  puts "symbol_equal=\#{Aaaa.symbol == list_of_symbols[1].call && list_of_symbols[0].call == Zzzz.symbol} \#{Zzzz.symbol}"
  puts "class_same=\#{Aaaa.klass == list_of_classes[1].call && list_of_classes[0].call == Zzzz.klass} \#{Zzzz.klass.name}"
  CRYSTAL

private IDENTITY_PROGRAM_OUTPUT = <<-TEXT
  39
  39
  count=6 side_effects=1
  work_literals_same=true work_symbols_same=true
  same_literal_a_z=true a_m=true
  proc_call=5 9 13 17
  1
  caught ProbeError: probe 5
  symbol_equal=true shared_symbol
  class_same=true Counter

  TEXT

describe "Compiler#release_partitions?" do
  it "is on by default" do
    Crystal::Compiler.new.release_partitions?.should be_true
  end

  it "builds programs that behave the same partitioned and optimized as one module" do
    needs_module_splitting
    with_tempfile("release_partitions") do |directory|
      Dir.mkdir_p(directory)
      {
        {"BETA = 2\n#{RELEASE_UNITS_PROGRAM}", expected_release_units_output},
        {ISLAND_PROGRAM, "#{ISLAND_PROGRAM_OUTPUT}\n"},
        {"require \"yaml\"\n#{ISLAND_BOUNDARY_PROGRAM}", ISLAND_BOUNDARY_PROGRAM_OUTPUT},
      }.each do |source, expected_output|
        partitioned_executable = compile_partition_program(directory, "partitioned", source)
        partition_record_filenames(directory).size.should eq(4)
        Process.capture(partitioned_executable).should eq(expected_output)

        whole_executable = compile_partition_program(directory, "whole", source, release_partitions: false)
        partition_record_filenames(directory).should be_empty
        Process.capture(whole_executable).should eq(expected_output)
      end
    end
  end

  it "keeps one class variable, constant, literal, symbol and exception class across the partitions" do
    needs_module_splitting
    with_tempfile("release_partitions_identity") do |directory|
      Dir.mkdir_p(directory)
      partitioned_executable = compile_partition_program(directory, "partitioned", IDENTITY_PROGRAM)
      Process.capture(partitioned_executable).should eq(IDENTITY_PROGRAM_OUTPUT)
      if nm = Process.find_executable("nm")
        # The functions that return a constant are folded into their callers
        # and removed; these stay.
        part_of = defining_partitions(nm, directory)
        part_of["Aaaa::work"].should_not eq(part_of["Zzzz::work"])
        part_of["Aaaa::raise_probe"].should_not eq(part_of["Zzzz::catch_probe"])
      end
      whole_executable = compile_partition_program(directory, "whole", IDENTITY_PROGRAM, release_partitions: false)
      Process.capture(whole_executable).should eq(IDENTITY_PROGRAM_OUTPUT)
    end
  end

  it "keeps the objects of the partitions an edit did not change" do
    needs_module_splitting
    with_tempfile("release_partitions_edit") do |directory|
      Dir.mkdir_p(directory)
      compile_partition_program(directory, "first", "BETA = 2\n#{RELEASE_UNITS_PROGRAM}")
      first_build_times = part_object_modification_times(directory)
      unchanged_executable = compile_partition_program(directory, "unchanged", "BETA = 2\n#{RELEASE_UNITS_PROGRAM}")
      part_object_modification_times(directory).should eq(first_build_times)
      Process.capture(unchanged_executable).should eq(expected_release_units_output)

      edited_executable = compile_partition_program(directory, "edited", "BETA = 7\n#{RELEASE_UNITS_PROGRAM}")
      edited_build_times = part_object_modification_times(directory)
      kept_count = edited_build_times.zip(first_build_times).count { |edited_time, first_time| edited_time == first_time }
      kept_count.should be >= 1
      kept_count.should be < 4
      Process.capture(edited_executable).should eq(expected_release_units_output(7))
    end
  end

  it "rebuilds a partition whose exports changed even when its bitcode did not" do
    needs_module_splitting
    with_tempfile("release_partitions_exports") do |directory|
      Dir.mkdir_p(directory)
      compile_partition_program(directory, "first", "BETA = 2\n#{RELEASE_UNITS_PROGRAM}")
      first_build_times = part_object_modification_times(directory)
      # Records that name other exports than the partitions now have: each
      # partition must be optimized again after the exchange of names.
      partition_record_filenames(directory).each do |record_filename|
        record = Crystal::PartitionObjectRecord.from_json(File.read(record_filename))
        tampered_record = Crystal::PartitionObjectRecord.new(record.bitcode_hash, record.list_of_referenced_names,
          record.list_of_exports + ["no.such.export"], record.object_stamp)
        File.write(record_filename, tampered_record.to_json)
      end

      edited_executable = compile_partition_program(directory, "edited", "BETA = 7\n#{RELEASE_UNITS_PROGRAM}")
      part_object_modification_times(directory).zip(first_build_times).each do |edited_time, first_time|
        edited_time.should_not eq(first_time)
      end
      Process.capture(edited_executable).should eq(expected_release_units_output(7))
    end
  end

  it "rebuilds every partition after a build in another mode" do
    needs_module_splitting
    with_tempfile("release_partitions_modes") do |directory|
      Dir.mkdir_p(directory)
      source = "BETA = 2\n#{RELEASE_UNITS_PROGRAM}"
      compile_partition_program(directory, "partitioned", source)
      compile_partition_program(directory, "whole", source, release_partitions: false)
      partitioned_again_executable = compile_partition_program(directory, "partitioned_again", source)

      partition_record_filenames(directory).size.should eq(4)
      Process.capture(partitioned_again_executable).should eq(expected_release_units_output)
    end
  end

  it "links and runs a program with very few functions" do
    with_tempfile("release_partitions_tiny") do |directory|
      Dir.mkdir_p(directory)
      executable = compile_partition_program(directory, "tiny", <<-CRYSTAL, prelude: "empty")
        lib LibC
          fun putchar(character : Int32) : Int32
        end

        fun main(argc : Int32, argv : UInt8**) : Int32
          LibC.putchar(55)
          LibC.putchar(10)
          0
        end
        CRYSTAL

      Process.capture(executable).should eq("7\n")
    end
  end

  it "keeps the file and line of each frame in a backtrace, with full debug information" do
    with_tempfile("release_partitions_debug") do |directory|
      Dir.mkdir_p(directory)
      source = <<-CRYSTAL
        @[NoInline]
        def fail_with(value)
          raise "boom \#{value}" if value > 0
          value
        end

        @[NoInline]
        def call_failing(value)
          fail_with(value + 1) + 1
        end

        begin
          call_failing(ARGV.size)
        rescue ex
          ex.backtrace.each { |frame| puts frame }
        end
        CRYSTAL

      list_of_lines = {true, false}.map do |release_partitions|
        executable = compile_partition_program(directory, release_partitions ? "partitioned" : "whole", source,
          release_partitions: release_partitions, debug: Crystal::Debug::All, dsymutil: true)
        output = IO::Memory.new
        status = Process.run(executable, output: output, error: output)
        fail "#{executable} exited with #{status.exit_code}:\n#{output}" unless status.success?
        output.to_s.lines.compact_map(&.[/program\.cr:\d+/]?)
      end
      list_of_lines[0].should eq(["program.cr:3", "program.cr:9", "program.cr:13"])
      list_of_lines[1].should eq(list_of_lines[0])
    end
  end

  it "fails when a partition's object cannot be written, and keeps the other partitions for the next build" do
    needs_module_splitting
    with_tempfile("release_partitions_failure") do |directory|
      Dir.mkdir_p(directory)
      source = "BETA = 2\n#{RELEASE_UNITS_PROGRAM}"
      compile_partition_program(directory, "first", source)
      first_build_times = part_object_modification_times(directory)

      # Partition 2 has to be built again (its object is gone), and a
      # directory stands where its object is written.
      cache_directory = program_cache_directory(directory)
      File.delete(File.join(cache_directory, "_main.o3.p2of4.o"))
      blocked_path = File.join(cache_directory, "_main.o3.p2of4.o.tmp")
      Dir.mkdir(blocked_path)
      # LLVM cannot open the object it emits: it reports the system error.
      expect_raises(Exception, "Is a directory") do
        compile_partition_program(directory, "blocked", source)
      end
      File.exists?(File.join(cache_directory, "_main.o3.p2of4.partition")).should be_false

      Dir.delete(blocked_path)
      executable = compile_partition_program(directory, "recovered", source)
      times = part_object_modification_times(directory)
      {0, 1, 3}.each { |index| times[index].should eq(first_build_times[index]) }
      times[2].should_not eq(first_build_times[2])
      Process.capture(executable).should eq(expected_release_units_output)
    end
  end

  it "optimizes one partition at a time with one worker" do
    needs_module_splitting
    with_tempfile("release_partitions_one_worker") do |directory|
      Dir.mkdir_p(directory)
      program = File.join(directory, "program.cr")
      File.write(program, ISLAND_PROGRAM)
      compiler = Crystal::Compiler.new
      compiler.release!
      compiler.release_units = 4
      compiler.release_islands = false
      compiler.release_partition_workers = 1
      compiler.n_threads = 8
      ENV["CRYSTAL_SPEC_COMPILER_FLAGS"]?.try { |flags| compiler.flags.concat(flags.split) }
      compiler.compile(Crystal::Compiler::Source.new(program, File.read(program)), File.join(directory, "one_worker"))

      summary = compiler.last_list_of_unit_summaries.find! { |unit| unit.partition_count > 0 }
      summary.partition_worker_count.should eq(1)
      # A partition is read only once the one before it was optimized.
      list_of_timings = summary.list_of_partition_timings.sort_by(&.read_seconds)
      list_of_timings.size.should eq(4)
      list_of_timings.each_cons_pair do |earlier, later|
        later.read_seconds.should be >= earlier.read_seconds + earlier.optimize_seconds
      end
    end
  end

  it "builds the same objects one partition at a time as all at once" do
    needs_module_splitting
    with_tempfile("release_partitions_one_at_a_time") do |directory|
      Dir.mkdir_p(directory)
      list_of_builds = {8, 1}.map do |workers|
        FileUtils.rm_rf(program_cache_directory(directory))
        executable = compile_partition_program(directory, "workers#{workers}", ISLAND_PROGRAM, workers: workers)
        Process.capture(executable).should eq("#{ISLAND_PROGRAM_OUTPUT}\n")
        Array.new(4) { |index| File.read(File.join(program_cache_directory(directory), "_main.o3.p#{index}of4.o")) }
      end
      list_of_builds[0].should eq(list_of_builds[1])
    end
  end

  it "runs at most --threads partitions at a time, and builds the same objects with the limit as without" do
    needs_module_splitting
    with_tempfile("release_partitions_thread_limit") do |directory|
      Dir.mkdir_p(directory)
      program = File.join(directory, "program.cr")
      File.write(program, ISLAND_PROGRAM)
      list_of_builds = {8, 2}.map do |thread_limit|
        FileUtils.rm_rf(program_cache_directory(directory))
        compiler = Crystal::Compiler.new
        compiler.release!
        compiler.release_units = 4
        compiler.release_islands = false
        compiler.n_threads = thread_limit
        ENV["CRYSTAL_SPEC_COMPILER_FLAGS"]?.try { |flags| compiler.flags.concat(flags.split) }
        executable = File.join(directory, "threads#{thread_limit}")
        compiler.compile(Crystal::Compiler::Source.new(program, File.read(program)), executable)

        summary = compiler.last_list_of_unit_summaries.find! { |unit| unit.partition_count > 0 }
        summary.partition_count.should eq(4)
        summary.partition_worker_count.should eq({thread_limit, 4}.min)
        Process.capture(executable).should eq("#{ISLAND_PROGRAM_OUTPUT}\n")
        Array.new(4) { |index| File.read(File.join(program_cache_directory(directory), "_main.o3.p#{index}of4.o")) }
      end
      list_of_builds[0].should eq(list_of_builds[1])
    end
  end

  it "builds a default release in 16 partitions on 16 fast cores, and in 8 under a thread limit below 16" do
    needs_module_splitting
    with_tempfile("release_partitions_follow_machine") do |directory|
      Dir.mkdir_p(directory)
      program = File.join(directory, "program.cr")
      File.write(program, ISLAND_PROGRAM)
      {24 => 16, 4 => 8}.each do |thread_limit, expected_partition_count|
        compiler = Crystal::Compiler.new
        compiler.release!
        compiler.release_islands = false
        compiler.n_threads = thread_limit
        compiler.machine_cores = Crystal::MachineCores.new(fast_core_count: 16, core_count: 24)
        ENV["CRYSTAL_SPEC_COMPILER_FLAGS"]?.try { |flags| compiler.flags.concat(flags.split) }
        executable = File.join(directory, "threads#{thread_limit}")
        compiler.compile(Crystal::Compiler::Source.new(program, File.read(program)), executable)

        summary = compiler.last_list_of_unit_summaries.find! { |unit| unit.partition_count > 0 }
        summary.partition_count.should eq(expected_partition_count)
        summary.partition_worker_count.should be <= thread_limit
        Process.capture(executable).should eq("#{ISLAND_PROGRAM_OUTPUT}\n")
      end
    end
  end

  it "builds the same objects from a given count whatever cores the machine has" do
    needs_module_splitting
    with_tempfile("release_partitions_given_count") do |directory|
      Dir.mkdir_p(directory)
      program = File.join(directory, "program.cr")
      File.write(program, ISLAND_PROGRAM)
      list_of_machines = {
        Crystal::MachineCores.new(fast_core_count: 4, core_count: 10),
        Crystal::MachineCores.new(fast_core_count: 16, core_count: 24),
      }
      list_of_builds = list_of_machines.map_with_index do |machine_cores, index|
        FileUtils.rm_rf(program_cache_directory(directory))
        compiler = Crystal::Compiler.new
        compiler.release!
        compiler.release_units = 8
        compiler.release_islands = false
        compiler.n_threads = 8
        compiler.machine_cores = machine_cores
        ENV["CRYSTAL_SPEC_COMPILER_FLAGS"]?.try { |flags| compiler.flags.concat(flags.split) }
        executable = File.join(directory, "machine#{index}")
        compiler.compile(Crystal::Compiler::Source.new(program, File.read(program)), executable)

        summary = compiler.last_list_of_unit_summaries.find! { |unit| unit.partition_count > 0 }
        summary.partition_count.should eq(8)
        Process.capture(executable).should eq("#{ISLAND_PROGRAM_OUTPUT}\n")
        Array.new(8) { |part_index| File.read(File.join(program_cache_directory(directory), "_main.o3.p#{part_index}of8.o")) }
      end
      list_of_builds[0].should eq(list_of_builds[1])
    end
  end

  it "builds programs that behave the same whatever the number of partitions" do
    needs_module_splitting
    with_tempfile("release_partitions_counts") do |directory|
      Dir.mkdir_p(directory)
      program = File.join(directory, "program.cr")
      File.write(program, ISLAND_PROGRAM)
      {2, 8, 12, 16}.each do |release_units|
        compiler = Crystal::Compiler.new
        compiler.release!
        compiler.release_units = release_units
        compiler.release_islands = false
        compiler.n_threads = 8
        ENV["CRYSTAL_SPEC_COMPILER_FLAGS"]?.try { |flags| compiler.flags.concat(flags.split) }
        executable = File.join(directory, "units#{release_units}")
        compiler.compile(Crystal::Compiler::Source.new(program, File.read(program)), executable)

        summary = compiler.last_list_of_unit_summaries.find! { |unit| unit.partition_count > 0 }
        summary.partition_count.should eq(release_units)
        Process.capture(executable).should eq("#{ISLAND_PROGRAM_OUTPUT}\n")
      end
    end
  end

  it "builds the same objects from the same program" do
    needs_module_splitting
    with_tempfile("release_partitions_determinism") do |directory|
      Dir.mkdir_p(directory)
      list_of_builds = {"first", "second"}.map do |name|
        FileUtils.rm_rf(program_cache_directory(directory))
        executable = compile_partition_program(directory, name, ISLAND_PROGRAM)
        Process.capture(executable).should eq("#{ISLAND_PROGRAM_OUTPUT}\n")
        Array.new(4) { |index| File.read(File.join(program_cache_directory(directory), "_main.o3.p#{index}of4.o")) }
      end
      list_of_builds[0].should eq(list_of_builds[1])
    end
  end

  it "defines about the Crystal functions of the whole-module build, under the same names" do
    nm = Process.find_executable("nm")
    pending! "nm is not installed" unless nm

    with_tempfile("release_partitions_symbols") do |directory|
      Dir.mkdir_p(directory)
      partitioned_executable = compile_partition_program(directory, "partitioned", ISLAND_PROGRAM)
      whole_executable = compile_partition_program(directory, "whole", ISLAND_PROGRAM, release_partitions: false)

      list_of_partitioned_functions = function_symbol_names(nm, partitioned_executable).select { |name| name.includes?("::") || name.includes?("#") }
      list_of_whole_functions = function_symbol_names(nm, whole_executable).select { |name| name.includes?("::") || name.includes?("#") }
      list_of_partitioned_functions.any?(&.includes?("Crystal::Mica::Regex::")).should be_true
      # Calls across partitions keep some functions from being inlined and
      # removed, so the partitioned build defines more, and the inliner of a
      # smaller module inlines away some that the whole module keeps. How many
      # depends on the LLVM version (on LLVM 20 and 21 for this program: up to
      # 8% inlined away, up to a third more defined); these bounds catch a
      # split that renames or drops functions wholesale. That the program
      # behaves the same is checked above.
      list_of_inlined_away = list_of_whole_functions - list_of_partitioned_functions
      unless list_of_inlined_away.size <= list_of_whole_functions.size // 8
        fail "#{list_of_inlined_away.size} of #{list_of_whole_functions.size} functions of the whole-module build are missing: #{list_of_inlined_away.first(40).join(", ")}"
      end
      list_of_partitioned_functions.size.should be <= list_of_whole_functions.size * 3 // 2
    end
  end
end
