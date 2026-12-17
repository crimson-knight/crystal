require "../../spec_helper"
require "digest/sha256"

# A program without the prelude, so that each build takes a fraction of a
# second: it prints `Helper.value`, which is 111 when run without arguments.
private PROGRAM_SOURCE = <<-CRYSTAL
  require "primitives"
  require "./helper"

  lib LibC
    fun printf(format : UInt8*, ...) : Int32
  end

  class String
    def to_unsafe : UInt8*
      pointerof(@c)
    end
  end

  fun main(argc : Int32, argv : UInt8**) : Int32
    LibC.printf("%d\\n", Helper.value(argc))
    0
  end
  CRYSTAL

private HELPER_SOURCE = <<-CRYSTAL
  module Helper
    def self.value(argc : Int32) : Int32
      argc &+ 110
    end
  end
  CRYSTAL

# The segment size cuts a type whose module has many instructions:
# `Ledger`, whose functions call into another module.
private SEGMENTED_HELPER_SOURCE = <<-CRYSTAL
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

  module Helper
    def self.value(argc : Int32) : Int32
      value = argc
      {% for index in 0...24 %}
        value = Ledger.step{{index}}(value)
      {% end %}
      value
    end
  end
  CRYSTAL

# Writes a program of two files and returns the paths of helper.cr and
# program.cr. *helper_source* is the helper of the program without the
# prelude unless given.
private def write_program(directory : String, helper_source : String = HELPER_SOURCE,
                          program_source : String = PROGRAM_SOURCE) : {String, String}
  Dir.mkdir_p(directory)
  helper = File.join(directory, "helper.cr")
  program = File.join(directory, "program.cr")
  File.write(helper, helper_source)
  File.write(program, program_source)
  {helper, program}
end

# Builds incrementally, without debug information: an executable with debug
# information records the modification time of every object file, so two
# builds of the same program would differ.
private def build_incrementally(program : String, executable : String, *, module_segment_instructions : Int32? = nil,
                                link_flags : String? = nil) : Crystal::Compiler
  compiler = Crystal::Compiler.new
  compiler.incremental = true
  compiler.debug = Crystal::Debug::None
  compiler.n_threads = 2
  compiler.prelude = "empty"
  compiler.link_flags = link_flags
  module_segment_instructions.try { |count| compiler.module_segment_instructions = count }
  compiler.compile(Crystal::Compiler::Source.new(program, File.read(program)), executable)
  compiler
end

# Whether the build kept the executable it found: it skipped the whole
# compilation (no source and no setting changed) or only the linker (every
# object file was reused).
private def kept_the_executable?(compiler : Crystal::Compiler) : Bool
  compiler.compilation_skipped? || compiler.link_skipped?
end

private def digest_of(filename : String) : String
  Digest::SHA256.new.file(filename).hexfinal
end

private def empty_the_cache(program : String, executable : String) : Nil
  FileUtils.rm_rf(Crystal::CacheDir.instance.directory_for(program))
  File.delete?(executable)
end

private def cache_directory_of(program : String) : String
  Crystal::CacheDir.instance.directory_for(program)
end

# Gives *filename* a modification time a few seconds ahead, so that a build
# sees it as touched whatever the timestamp granularity of the file system.
private def touch_later(filename : String) : Nil
  File.touch(filename, Time.utc + 5.seconds)
end

{% if flag?(:unix) %}
  # The writer takes its own cache stripe before waiting for the physical
  # directory. Observing the held stripe rules out a slow compiler startup.
  private def writer_holds_stripe?(stripe : String) : Bool
    return false unless File.exists?(stripe)

    File.open(stripe) do |file|
      begin
        file.flock_shared(blocking: false) { false }
      rescue IO::Error
        true
      end
    end
  end
{% end %}

describe "Compiler with --incremental: skipping the linker" do
  it "keeps the executable when nothing changed, and when a touched file changes no object" do
    with_tempfile("link_skip_unchanged") do |directory|
      helper, program = write_program(directory)
      executable = File.join(directory, "program")

      kept_the_executable?(build_incrementally(program, executable)).should be_false
      record = Crystal::LinkRecord.read?(cache_directory_of(program)).should_not be_nil
      record.output_filename.should eq(File.expand_path(executable))
      record.list_of_module_hashes.should_not be_empty
      record.list_of_module_hashes.each(&.should_not(be_nil))
      digest_before = digest_of(executable)

      build_incrementally(program, executable).compilation_skipped?.should be_true
      # A touched file is compiled again; every object file comes out the
      # same, and the linker is skipped.
      touch_later(helper)
      rebuild = build_incrementally(program, executable)
      rebuild.compilation_skipped?.should be_false
      rebuild.link_skipped?.should be_true
      digest_of(executable).should eq(digest_before)
      Process.capture(executable).should eq("111\n")
    end
  end

  it "links again when a build-shape setting returns to a value whose objects are still cached" do
    with_tempfile("link_skip_segments") do |directory|
      _, program = write_program(directory, SEGMENTED_HELPER_SOURCE)
      executable = File.join(directory, "program")

      build_incrementally(program, executable)
      clean_digest = digest_of(executable)
      empty_the_cache(program, executable)
      build_incrementally(program, executable, module_segment_instructions: 200)
      clean_segmented_digest = digest_of(executable)
      clean_segmented_digest.should_not eq(clean_digest)

      empty_the_cache(program, executable)
      build_incrementally(program, executable)
      build_incrementally(program, executable, module_segment_instructions: 200)
      digest_of(executable).should eq(clean_segmented_digest)
      # Every object of the first build is still in the cache and is reused;
      # the executable at the output path is the segmented one.
      kept_the_executable?(build_incrementally(program, executable)).should be_false
      digest_of(executable).should eq(clean_digest)
    end
  end

  it "links again when the link flags change and every object is reused" do
    with_tempfile("link_skip_link_flags") do |directory|
      _, program = write_program(directory)
      executable = File.join(directory, "program")

      build_incrementally(program, executable)
      digest_before = digest_of(executable)
      # A linker option that changes the executable and that the host linker knows.
      rebuild = build_incrementally(program, executable, link_flags: {% if flag?(:darwin) %}"-Wl,-headerpad,0x4000"{% else %}"-Wl,--build-id=0x0123456789abcdef"{% end %})
      rebuild.compilation_skipped?.should be_false
      rebuild.link_skipped?.should be_false
      digest_of(executable).should_not eq(digest_before)
      Process.capture(executable).should eq("111\n")
    end
  end

  it "links again when the executable at the output path comes from an earlier state of the program" do
    with_tempfile("link_skip_output_paths") do |directory|
      helper, program = write_program(directory)
      first_executable = File.join(directory, "first")
      second_executable = File.join(directory, "second")

      build_incrementally(program, first_executable)
      Process.capture(first_executable).should eq("111\n")

      File.write(helper, HELPER_SOURCE.sub("110", "111"))
      touch_later(helper)
      build_incrementally(program, second_executable)
      Process.capture(second_executable).should eq("112\n")

      # Nothing changed since the build before, so every object is reused,
      # and an executable is at the output path: the one that prints 111.
      kept_the_executable?(build_incrementally(program, first_executable)).should be_false
      Process.capture(first_executable).should eq("112\n")
    end
  end

  it "links again when the executable was deleted" do
    with_tempfile("link_skip_deleted") do |directory|
      _, program = write_program(directory)
      executable = File.join(directory, "program")

      build_incrementally(program, executable)
      File.delete(executable)
      kept_the_executable?(build_incrementally(program, executable)).should be_false
      Process.capture(executable).should eq("111\n")
    end
  end

  it "links again when something else replaced the executable" do
    with_tempfile("link_skip_replaced") do |directory|
      _, program = write_program(directory)
      executable = File.join(directory, "program")

      build_incrementally(program, executable)
      File.write(executable, "#!/bin/sh\necho replaced\n")
      File.chmod(executable, 0o755)
      touch_later(executable)
      Process.capture(executable).should eq("replaced\n")

      kept_the_executable?(build_incrementally(program, executable)).should be_false
      Process.capture(executable).should eq("111\n")
    end
  end

  it "links again when the record of the link is missing" do
    with_tempfile("link_skip_no_record") do |directory|
      _, program = write_program(directory)
      executable = File.join(directory, "program")

      build_incrementally(program, executable)
      Crystal::LinkRecord.delete(cache_directory_of(program))
      kept_the_executable?(build_incrementally(program, executable)).should be_false
      build_incrementally(program, executable).compilation_skipped?.should be_true
    end
  end

  it "links again when the record of the link is truncated, or was written with other fields" do
    with_tempfile("link_skip_bad_record") do |directory|
      _, program = write_program(directory)
      executable = File.join(directory, "program")
      record_filename = Crystal::LinkRecord.filename(cache_directory_of(program))

      build_incrementally(program, executable)
      record_text = File.read(record_filename)
      File.write(record_filename, record_text[0, record_text.size // 2])
      Crystal::LinkRecord.read?(cache_directory_of(program)).should be_nil
      kept_the_executable?(build_incrementally(program, executable)).should be_false

      # A record from a compiler that kept no bitcode hashes.
      File.write(record_filename, File.read(record_filename).sub(/,?"list_of_module_hashes":\[[^\]]*\]/, ""))
      Crystal::LinkRecord.read?(cache_directory_of(program)).should be_nil
      kept_the_executable?(build_incrementally(program, executable)).should be_false
      Process.capture(executable).should eq("111\n")
    end
  end

  # An interrupted build can rewrite an object file within the timestamp
  # granularity of the file system (one second on some) at the same size,
  # and write the unit's new `.hash` record, before it reaches the linker:
  # the stamps in the link record still match, the bitcode hash does not.
  # Here the link record is given another bitcode hash for one unit, which
  # is the state such a build leaves.
  it "links again when a unit's bitcode hash differs from the one the link record names" do
    with_tempfile("link_skip_module_hash") do |directory|
      helper, program = write_program(directory)
      executable = File.join(directory, "program")
      record_filename = Crystal::LinkRecord.filename(cache_directory_of(program))

      build_incrementally(program, executable)
      record_text = File.read(record_filename)
      first_module_hash = Crystal::LinkRecord.from_json(record_text).list_of_module_hashes.compact.first
      File.write(record_filename, record_text.sub(first_module_hash, "0" * first_module_hash.size))

      touch_later(helper)
      rebuild = build_incrementally(program, executable)
      rebuild.compilation_skipped?.should be_false
      rebuild.link_skipped?.should be_false
      Crystal::LinkRecord.read?(cache_directory_of(program)).should_not be_nil
      build_incrementally(program, executable).compilation_skipped?.should be_true
    end
  end

  it "keeps a build of another program from linking to the output path while this build links and records it" do
    with_tempfile("link_skip_two_programs") do |directory|
      _, first_program = write_program(File.join(directory, "first"))
      _, second_program = write_program(File.join(directory, "second"), HELPER_SOURCE.sub("110", "221"))
      executable = File.expand_path(File.join(directory, "program"))

      build_incrementally(first_program, executable)
      Process.capture(executable).should eq("111\n")

      # While the lock is held (as by a build between its link and its
      # record), the second program's build waits before it links.
      second_build_done = Channel(Crystal::Compiler).new
      File.open(Crystal::LinkRecord.output_lock_filename(executable), "w") do |lock_file|
        lock_file.flock_exclusive do
          spawn { second_build_done.send(build_incrementally(second_program, executable)) }
          sleep 2.seconds
          Process.capture(executable).should eq("111\n")
        end
      end
      kept_the_executable?(second_build_done.receive).should be_false
      Process.capture(executable).should eq("222\n")

      # Each program's record names only the executable its build linked.
      kept_the_executable?(build_incrementally(first_program, executable)).should be_false
      Process.capture(executable).should eq("111\n")
      kept_the_executable?(build_incrementally(second_program, executable)).should be_false
      Process.capture(executable).should eq("222\n")
    end
  end

  {% if flag?(:unix) %}
    {"--incremental", "--no-cache"}.each do |mode|
      it "excludes a #{mode} writer through a symlink from another cache" do
        with_tempfile("link_skip_alias_#{mode}") do |directory|
          real = File.join(directory, "real")
          _, first = write_program(real)
          _, second = write_program(File.join(directory, "second"), HELPER_SOURCE.sub("110", "221"))
          # A public -o may look exactly like an exclusive reservation.
          output = File.join(real, "crystal-run-spec-pid#{Process.pid}-abcd1234.tmp")
          build_incrementally(first, output)
          Process.capture(output).should eq("111\n")
          original = digest_of(output)
          link = File.join(directory, "alias")
          File.symlink(output, link)
          cache = File.join(directory, "other-cache")
          stripe = File.join(cache, File.basename(Crystal::LinkRecord.output_lock_filename(File.realpath(output))))
          compiler = ENV.fetch("CRYSTAL_SPEC_COMPILER_BIN") { File.expand_path(".build/crystal") }
          args = ["build", second, "--prelude=empty", "--no-debug", mode, "--threads", "2", "-o", link]
          args << "--no-object-stage-handoff" if mode == "--incremental"
          errors = IO::Memory.new

          writer = Crystal::LinkRecord.with_output_lock(output) do
            File.open(real) do |parent|
              expect_raises(IO::Error) { parent.flock_shared(blocking: false) }
            end
            process = Process.new(compiler, args, env: {"CRYSTAL_CACHE_DIR" => cache}, error: errors)
            begin
              deadline = Time.instant + 60.seconds
              until writer_holds_stripe?(stripe) || process.terminated? || Time.instant > deadline
                sleep 10.milliseconds
              end
              writer_holds_stripe?(stripe).should be_true, errors.to_s
              digest_of(output).should eq(original)
              Process.capture(output).should eq("111\n")
              process
            rescue ex
              process.terminate(graceful: false) unless process.terminated?
              process.wait
              raise ex
            end
          end
          writer.wait.exit_code.should eq(0), errors.to_s
          File.symlink?(link).should be_true
          Process.capture(output).should eq("222\n")
          File.open(real) { |parent| parent.flock_exclusive(blocking: false) }
        end
      end
    end
  {% end %}

  it "locks one output path at a time" do
    with_tempfile("link_skip_output_lock") do |directory|
      executable = File.expand_path(File.join(directory, "program"))

      Crystal::LinkRecord.with_output_lock(executable) do
        File.open(Crystal::LinkRecord.output_lock_filename(executable), "w") do |lock_file|
          expect_raises(IO::Error) { lock_file.flock_exclusive(blocking: false) }
        end
      end
      File.open(Crystal::LinkRecord.output_lock_filename(executable), "w") do |lock_file|
        lock_file.flock_exclusive(blocking: false)
        lock_file.flock_unlock
      end
    end
  end
end
