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
      # Touching a file without changing its content reuses the build.
      touch_later(helper)
      build_incrementally(program, executable).compilation_skipped?.should be_true
      # A comment edit changes the file content so compilation runs; every
      # object file comes out the same, and the linker is skipped.
      File.write(helper, HELPER_SOURCE + "# comment\n")
      rebuild = build_incrementally(program, executable)
      rebuild.compilation_skipped?.should be_false
      rebuild.link_skipped?.should be_true
      digest_of(executable).should eq(digest_before)
      Process.capture(executable).should eq("111\n")
    end
  end

  it "reports a missing input after a change and preserves the last successful executable" do
    with_tempfile("link_skip_lost_input") do |directory|
      helper, program = write_program(directory)
      executable = File.join(directory, "program")
      build_incrementally(program, executable)
      build_incrementally(program, executable).compilation_skipped?.should be_true
      Process.capture(executable).should eq("111\n")

      File.write(helper, HELPER_SOURCE.sub("110", "1200"))
      build_incrementally(program, executable).compilation_skipped?.should be_false
      Process.capture(executable).should eq("1201\n")
      previous_digest = digest_of(executable)

      File.delete(helper)
      expect_raises(Crystal::CodeError, "can't find file './helper'") do
        build_incrementally(program, executable)
      end
      digest_of(executable).should eq(previous_digest)
      Process.capture(executable).should eq("1201\n")

      File.write(helper, HELPER_SOURCE)
      build_incrementally(program, executable).compilation_skipped?.should be_false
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

      File.write(helper, HELPER_SOURCE + "# force rebuild\n")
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
          entered = File.join(directory, "linking")
          release = File.join(directory, "publish")
          linker = File.join(directory, "second-cc")
          File.write(linker, <<-SH)
            #!/bin/sh
            touch #{Process.quote_posix(entered)} || exit 1
            tries=600
            until [ -f #{Process.quote_posix(release)} ]; do
              if [ "$tries" -eq 0 ]; then
                echo 'timed out waiting for publication' >&2
                exit 1
              fi
              sleep 0.1
              tries=$((tries - 1))
            done
            exec cc "$@"
            SH
          File.chmod(linker, 0o755_u16)

          writer = Crystal::LinkRecord.with_output_lock(output) do
            File.open(real) do |parent|
              expect_raises(IO::Error) { parent.flock_shared(blocking: false) }
            end
            process = Process.new(compiler, args, env: {"CRYSTAL_CACHE_DIR" => cache, "CC" => linker}, error: errors)
            begin
              deadline = Time.instant + 60.seconds
              until writer_holds_stripe?(stripe) || process.terminated? || Time.instant > deadline
                sleep 10.milliseconds
              end
              writer_holds_stripe?(stripe).should be_true, errors.to_s
              File.exists?(entered).should be_false
              digest_of(output).should eq(original)
              Process.capture(output).should eq("111\n")
              process
            rescue ex
              File.write(release, "")
              process.terminate(graceful: false) unless process.terminated?
              process.wait
              raise ex
            end
          end
          # The first lock is gone. Only the second writer can now keep
          # this probe out while its linker waits to publish.
          begin
            deadline = Time.instant + 60.seconds
            until File.exists?(entered) || writer.terminated? || Time.instant > deadline
              sleep 10.milliseconds
            end
            File.exists?(entered).should be_true, errors.to_s
            File.open(real) do |parent|
              expect_raises(IO::Error) { parent.flock_shared(blocking: false) }
            end
            digest_of(output).should eq(original)
          ensure
            File.write(release, "")
            status = writer.wait
          end
          status.exit_code.should eq(0), errors.to_s
          File.symlink?(link).should be_true
          Process.capture(output).should eq("222\n")
          File.open(real) { |parent| parent.flock_exclusive(blocking: false) }
        end
      end
    end
  {% end %}
end

# Whether *event* arrives *within* the limit. Two links that take turns by
# mistake never send it, and the limit turns that into a failed example.
private def happens?(event : Channel(Nil), *, within : Time::Span = 30.seconds) : Bool
  select
  when event.receive
    true
  when timeout(within)
    false
  end
end

# Builds *program* the way `crystal run --incremental` does.
private def build_into_reservation(program : String, reservation : Crystal::TempExecutable::Reservation) : Crystal::Compiler
  compiler = Crystal::Compiler.new
  compiler.incremental = true
  compiler.debug = Crystal::Debug::None
  compiler.n_threads = 2
  compiler.prelude = "empty"
  compiler.build([Crystal::Compiler::Source.new(program, File.read(program))], reservation)
  compiler
end

private def with_reserved_executable(directory : String, & : Crystal::TempExecutable::Reservation ->) : Nil
  reservation = Crystal::TempExecutable::Reservation.new("spec", directory)
  begin
    yield reservation
  ensure
    reservation.close
  end
end

describe ".with_output_lock" do
  it "locks one output path at a time" do
    with_tempfile("link_skip_output_lock") do |directory|
      Dir.mkdir_p(directory)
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

  context "at the boundary of a shared directory" do
    it "leaves the reserved path's stripe available for another reservation" do
      pending! "requires POSIX output locks" unless {{ flag?(:unix) }}
      with_tempfile("shared_parent") do |directory|
        Dir.mkdir_p(directory)
        with_reserved_executable(directory) do |reservation|
          stripe = Crystal::LinkRecord.output_lock_filename(reservation.path)
          File.open(directory) do |parent|
            parent.flock_exclusive(blocking: false) { }
            Crystal::LinkRecord.with_output_lock(reservation.path, reservation) do
              reservation.@placeholder.closed?.should be_false
              File.open(stripe, "w") { |file| file.flock_exclusive(blocking: false) }
              parent.flock_shared(blocking: false) { }
              expect_raises(IO::Error) { parent.flock_exclusive(blocking: false) }
            end
            parent.flock_exclusive(blocking: false) { }
          end
        end
      end
    end
  end

  context "with two links in progress in one folder" do
    it "lets the link of a second reservation start and finish inside the first" do
      pending! "requires POSIX output locks" unless {{ flag?(:unix) }}
      with_tempfile("overlapping_links") do |directory|
        Dir.mkdir_p(directory)
        with_reserved_executable(directory) do |first|
          with_reserved_executable(directory) do |second|
            list_of_steps = [] of String
            first_started = Channel(Nil).new(1)
            second_ended = Channel(Nil).new(1)
            first_ended = Channel(Nil).new(1)

            spawn do
              Crystal::LinkRecord.with_output_lock(first.path, first) do
                list_of_steps << "first link starts"
                first_started.send(nil)
                list_of_steps << "first link gives up" unless happens?(second_ended)
                list_of_steps << "first link ends"
              end
              first_ended.send(nil)
            end
            happens?(first_started).should be_true

            spawn do
              Crystal::LinkRecord.with_output_lock(second.path, second) { list_of_steps << "second link runs" }
              second_ended.send(nil)
            end
            happens?(first_ended).should be_true

            list_of_steps.should eq(["first link starts", "second link runs", "first link ends"])
          end
        end
      end
    end

    # The same path shares a cache stripe. A path through a linked folder has
    # a stripe of its own, so only the lock of the physical folder is left.
    {"the same path", "a path through a linked folder"}.each do |route|
      it "makes a second link to one output wait for the first, by #{route}" do
        pending! "requires POSIX output locks" unless {{ flag?(:unix) }}
        with_tempfile("serialized_links") do |directory|
          real = File.join(directory, "real")
          Dir.mkdir_p(real)
          alias_folder = File.join(directory, "alias")
          File.symlink(real, alias_folder)
          output = File.join(real, "app")
          second_output = route == "the same path" ? output : File.join(alias_folder, "app")
          list_of_steps = [] of String
          second_asked = Channel(Nil).new(1)
          second_ended = Channel(Nil).new(1)

          Crystal::LinkRecord.with_output_lock(output) do
            list_of_steps << "first link starts"
            spawn do
              second_asked.send(nil)
              Crystal::LinkRecord.with_output_lock(second_output) { list_of_steps << "second link runs" }
              second_ended.send(nil)
            end
            happens?(second_asked).should be_true
            happens?(second_ended, within: 500.milliseconds).should be_false
            list_of_steps << "first link ends"
          end
          happens?(second_ended).should be_true

          list_of_steps.should eq(["first link starts", "first link ends", "second link runs"])
        end
      end
    end

    it "rebuilds an unchanged program into a reservation while another reservation links" do
      pending! "requires POSIX output locks" unless {{ flag?(:unix) }}
      with_tempfile("unchanged_private_build") do |directory|
        _, program = write_program(directory)
        with_reserved_executable(directory) do |reservation|
          build_into_reservation(program, reservation)
          Process.capture(reservation.path).should eq("111\n")
        end

        with_reserved_executable(directory) do |other|
          with_reserved_executable(directory) do |reservation|
            build_ended = Channel(Nil).new(1)
            built_during_link = Crystal::LinkRecord.with_output_lock(other.path, other) do
              spawn do
                build_into_reservation(program, reservation).compilation_skipped?.should be_false
                build_ended.send(nil)
              end
              happens?(build_ended)
            end
            built_during_link.should be_true
            Process.capture(reservation.path).should eq("111\n")
          end
        end
      end
    end
  end

  context "just past the boundary with the wrong name" do
    it "rejects another reservation even in the same cache" do
      pending! "requires POSIX output locks" unless {{ flag?(:unix) }}
      with_tempfile("unrelated_private") do |directory|
        Dir.mkdir_p(directory)
        with_reserved_executable(directory) do |first|
          with_reserved_executable(directory) do |second|
            expect_raises(Crystal::CompilerError, "lost temporary output reservation: #{second.path}") do
              Crystal::LinkRecord.with_output_lock(second.path, first) { fail "entered second link" }
            end
          end
        end
      end
    end
  end
end

describe ".destination" do
  it "retains an ordinary output before its first link" do
    with_tempfile("new_app") do |output|
      Crystal::LinkRecord.destination(output).should eq(File.expand_path(output))
    end
  end

  context "at the boundary of a final alias" do
    it "resolves the symlink before the linker chooses the output" do
      pending! "requires POSIX output locks" unless {{ flag?(:unix) }}
      with_tempfile("target", "alias") do |target, link|
        File.write(target, "")
        File.symlink(target, link)
        Crystal::LinkRecord.destination(link).should eq(File.realpath(target))
      end
    end
  end

  context "just past the boundary with the target missing" do
    it "rejects a dangling alias" do
      pending! "requires POSIX output locks" unless {{ flag?(:unix) }}
      with_tempfile("absent", "alias") do |target, link|
        File.symlink(target, link)
        expect_raises(File::NotFoundError, "Error resolving real path: '#{link}'") { Crystal::LinkRecord.destination(link) }
      end
    end
  end
end

describe ".new" do
  it "gives two reservations distinct placeholders in the same directory" do
    with_tempfile("independent_names") do |directory|
      Dir.mkdir_p(directory)
      with_reserved_executable(directory) do |first|
        with_reserved_executable(directory) do |second|
          first.path.should_not eq(second.path)
          first.owns?(second.path).should be_false
          second.owns?(first.path).should be_false
        end
      end
    end
  end

  context "at the boundary of an empty reserved file" do
    it "records the name created in the cache" do
      pending! "requires POSIX output locks" unless {{ flag?(:unix) }}
      with_tempfile("reserved_name") do |directory|
        Dir.mkdir_p(directory)
        with_reserved_executable(directory) do |reservation|
          File.dirname(reservation.path).should eq(directory)
          File.size(reservation.path).should eq(0)
          reservation.owns?(reservation.path).should be_true
        end
      end
    end
  end

  context "just past the boundary with a missing parent" do
    it "refuses the reservation" do
      with_tempfile("absent_parent") do |directory|
        expect_raises(File::NotFoundError, "Error creating temporary file: '#{directory}/") { Crystal::TempExecutable::Reservation.new("spec", directory) }
      end
    end
  end
end

describe "#owns?" do
  it "recognizes only the original empty file at the path it reserved" do
    pending! "requires POSIX output locks" unless {{ flag?(:unix) }}
    with_tempfile("private_identity") do |directory|
      Dir.mkdir_p(directory)
      with_reserved_executable(directory) do |reservation|
        path = reservation.path
        moved = File.join(directory, "moved")
        reservation.owns?(path).should be_true
        File.rename(path, moved)
        reservation.owns?(moved).should be_false
        reservation.owns?(path).should be_false
        File.write(path, "")
        reservation.owns?(path).should be_false
        File.rename(moved, path)
        reservation.owns?(path).should be_true
        File.write(path, "x")
        reservation.owns?(path).should be_false
      end
    end
  end

  context "at the boundary of one name for the placeholder" do
    it "allows the original name again once the hard link is gone" do
      pending! "requires POSIX output locks" unless {{ flag?(:unix) }}
      with_tempfile("private_alias") do |directory|
        Dir.mkdir_p(directory)
        with_reserved_executable(directory) do |reservation|
          other = File.join(directory, "other")
          reservation.owns?(reservation.path).should be_true
          File.link(reservation.path, other)
          reservation.owns?(reservation.path).should be_false
          File.delete(other)
          reservation.owns?(reservation.path).should be_true
        end
      end
    end
  end

  context "just past the boundary with the placeholder missing" do
    it "refuses to enter the private link and releases the parent" do
      pending! "requires POSIX output locks" unless {{ flag?(:unix) }}
      with_tempfile("missing_reservation") do |directory|
        Dir.mkdir_p(directory)
        with_reserved_executable(directory) do |reservation|
          File.delete(reservation.path)
          expect_raises(Crystal::CompilerError, "lost temporary output reservation: #{reservation.path}") do
            Crystal::LinkRecord.with_output_lock(reservation.path, reservation) { fail "linked without a reservation" }
          end
          File.open(directory) { |parent| parent.flock_exclusive(blocking: false) }
        end
      end
    end
  end
end

describe "#with_output_lock" do
  it "passes the private link result through the lock" do
    pending! "requires POSIX output locks" unless {{ flag?(:unix) }}
    with_tempfile("private_link") do |directory|
      Dir.mkdir_p(directory)
      with_reserved_executable(directory) do |reservation|
        reservation.with_output_lock(reservation.path) { :linked }.should eq(:linked)
        reservation.lost?.should be_false
      end
    end
  end

  context "at the boundary of a failed linker" do
    it "releases the parent and keeps cleanup enabled for its own output" do
      pending! "requires POSIX output locks" unless {{ flag?(:unix) }}
      with_tempfile("failed_link") do |directory|
        Dir.mkdir_p(directory)
        with_reserved_executable(directory) do |reservation|
          expect_raises(IO::Error, "failed link") do
            reservation.with_output_lock(reservation.path) { raise IO::Error.new("failed link") }
          end
          reservation.lost?.should be_false
          File.open(directory) { |parent| parent.flock_exclusive(blocking: false) }
        end
      end
    end
  end

  context "just past the boundary with the descriptor closed" do
    it "refuses the link and leaves the file alone" do
      pending! "requires POSIX output locks" unless {{ flag?(:unix) }}
      with_tempfile("released_reservation") do |directory|
        Dir.mkdir_p(directory)
        with_reserved_executable(directory) do |reservation|
          reservation.close
          expect_raises(Crystal::CompilerError, "lost temporary output reservation: #{reservation.path}") do
            reservation.with_output_lock(reservation.path) { fail "linked after close" }
          end
          reservation.lost?.should be_true
          File.size(reservation.path).should eq(0)
        end
      end
    end
  end
end

describe "#cleanup" do
  it "removes an owned placeholder if the compiler exits before linking" do
    with_tempfile("early_exit") do |directory|
      Dir.mkdir_p(directory)
      with_reserved_executable(directory) do |reservation|
        File.exists?(reservation.path).should be_true
        reservation.cleanup
        reservation.@placeholder.closed?.should be_true
        File.exists?(reservation.path).should be_false
      end
    end
  end

  context "at the boundary of linker startup" do
    it "removes its own partial output after an interrupted link" do
      pending! "requires POSIX output locks" unless {{ flag?(:unix) }}
      with_tempfile("partial_link") do |directory|
        Dir.mkdir_p(directory)
        with_reserved_executable(directory) do |reservation|
          reservation.@link_started.should be_false
          reservation.with_output_lock(reservation.path) do
            reservation.@link_started.should be_true
            File.write(reservation.path, "partial")
          end
          reservation.cleanup
          reservation.lost?.should be_false
          File.exists?(reservation.path).should be_false
        end
      end
    end
  end

  context "just past the boundary with a replacement before linker startup" do
    it "leaves another writer's file intact on repeated cleanup" do
      pending! "requires POSIX output locks" unless {{ flag?(:unix) }}
      with_tempfile("early_replacement") do |directory|
        Dir.mkdir_p(directory)
        with_reserved_executable(directory) do |reservation|
          File.delete(reservation.path)
          File.write(reservation.path, "another writer")
          reservation.owns?(reservation.path).should be_false
          reservation.cleanup
          reservation.lost?.should be_true
          reservation.cleanup
          File.read(reservation.path).should eq("another writer")
        end
      end
    end
  end
end

describe "#close" do
  it "closes the descriptor even if the caller releases it twice" do
    pending! "requires POSIX output locks" unless {{ flag?(:unix) }}
    with_tempfile("close_twice") do |directory|
      Dir.mkdir_p(directory)
      with_reserved_executable(directory) do |reservation|
        reservation.@placeholder.close_on_exec?.should be_true
        reservation.@placeholder.closed?.should be_false
        reservation.close
        reservation.@placeholder.closed?.should be_true
        reservation.close
        reservation.owns?(reservation.path).should be_false
      end
    end
  end

  context "at the boundary of the link" do
    it "keeps the original descriptor open through validation and the link" do
      pending! "requires POSIX output locks" unless {{ flag?(:unix) }}
      with_tempfile("live_placeholder") do |directory|
        Dir.mkdir_p(directory)
        with_reserved_executable(directory) do |reservation|
          Crystal::LinkRecord.with_output_lock(reservation.path, reservation) do
            reservation.@placeholder.closed?.should be_false
            reservation.@placeholder.info.same_file?(File.info(reservation.path)).should be_true
          end
          reservation.close
          reservation.@placeholder.closed?.should be_true
        end
      end
    end
  end

  context "just past the boundary with an unlinked and recreated empty placeholder" do
    it "refuses the replacement, closes the original and releases the parent" do
      pending! "requires POSIX output locks" unless {{ flag?(:unix) }}
      with_tempfile("empty_replacement") do |directory|
        _, program = write_program(directory)
        compiler = Crystal::Compiler.new
        compiler.prelude = "empty"
        compiler.debug = Crystal::Debug::None
        sources = [Crystal::Compiler::Source.new(program, File.read(program))]
        with_reserved_executable(directory) do |reservation|
          path = reservation.path
          reservation.owns?(path).should be_true
          File.delete(path)
          reservation.@placeholder.closed?.should be_false
          reservation.owns?(path).should be_false
          File.write(path, "")
          replacement = File.info(path)
          reservation.@placeholder.info.same_file?(replacement).should be_false
          expect_raises(Crystal::CompilerError, "lost temporary output reservation: #{path}") do
            compiler.build(sources, reservation)
          end
          reservation.lost?.should be_true
          reservation.@placeholder.closed?.should be_true
          reservation.cleanup
          replacement.same_file?(File.info(path)).should be_true
          File.size(path).should eq(0)
          File.open(directory) { |parent| parent.flock_exclusive(blocking: false) }
        end
      end
    end
  end
end

describe "#build" do
  it "publishes a public output with a reserved-looking name" do
    with_tempfile("public_lookalike") do |directory|
      _, program = write_program(directory)
      output = File.join(directory, "crystal-run-spec-pid#{Process.pid}-abcd1234.tmp")
      compiler = Crystal::Compiler.new
      compiler.prelude = "empty"
      compiler.debug = Crystal::Debug::None
      compiler.build([Crystal::Compiler::Source.new(program, File.read(program))], output)
      Process.capture(output).should eq("111\n")
    end
  end

  context "at the boundary of the first link" do
    it "replaces an empty reservation with the program and clears ownership" do
      pending! "requires POSIX output locks" unless {{ flag?(:unix) }}
      with_tempfile("reserved_product") do |directory|
        _, program = write_program(directory)
        compiler = Crystal::Compiler.new
        compiler.prelude = "empty"
        compiler.debug = Crystal::Debug::None
        sources = [Crystal::Compiler::Source.new(program, File.read(program))]
        with_reserved_executable(directory) do |reservation|
          reservation.owns?(reservation.path).should be_true
          compiler.build(sources, reservation)
          reservation.@placeholder.closed?.should be_true
          reservation.owns?(reservation.path).should be_false
          Process.capture(reservation.path).should eq("111\n")
          compiler.build(sources, File.join(directory, "public"))
          Process.capture(File.join(directory, "public")).should eq("111\n")
        end
      end
    end
  end

  context "just past the boundary with a directory replacing the reservation" do
    it "refuses the directory replacement and preserves its contents" do
      pending! "requires POSIX output locks" unless {{ flag?(:unix) }}
      with_tempfile("directory_replacement") do |directory|
        _, program = write_program(directory)
        compiler = Crystal::Compiler.new
        compiler.prelude = "empty"
        compiler.debug = Crystal::Debug::None
        sources = [Crystal::Compiler::Source.new(program, File.read(program))]
        with_reserved_executable(directory) do |reservation|
          path = reservation.path
          reservation.owns?(path).should be_true
          File.delete(path)
          Dir.mkdir_p(path)
          sentinel = File.join(path, "keep")
          File.write(sentinel, "other writer")
          reservation.owns?(path).should be_false
          expect_raises(Crystal::CompilerError, "lost temporary output reservation: #{path}") do
            compiler.build(sources, reservation)
          end
          reservation.lost?.should be_true
          reservation.@placeholder.closed?.should be_true
          File.open(directory) { |parent| parent.flock_exclusive(blocking: false) }
          reservation.cleanup
          File.read(sentinel).should eq("other writer")
          output = File.join(directory, "public")
          compiler.build(sources, output)
          Process.capture(output).should eq("111\n")
        end
      end
    end
  end

  context "just past the boundary with a byte in the placeholder" do
    it "preserves the replacement and clears ownership after failure" do
      pending! "requires POSIX output locks" unless {{ flag?(:unix) }}
      with_tempfile("occupied_product") do |directory|
        _, program = write_program(directory)
        compiler = Crystal::Compiler.new
        compiler.prelude = "empty"
        compiler.debug = Crystal::Debug::None
        sources = [Crystal::Compiler::Source.new(program, File.read(program))]
        with_reserved_executable(directory) do |reservation|
          File.write(reservation.path, "x")
          expect_raises(Crystal::CompilerError, "lost temporary output reservation: #{reservation.path}") do
            compiler.build(sources, reservation)
          end
          reservation.@placeholder.closed?.should be_true
          reservation.lost?.should be_true
          reservation.cleanup
          File.read(reservation.path).should eq("x")
          compiler.build(sources, File.join(directory, "public"))
          Process.capture(File.join(directory, "public")).should eq("111\n")
        end
      end
    end
  end
end

describe "#compile_configure_program" do
  it "records the real product reached through the public alias" do
    pending! "requires POSIX output locks" unless {{ flag?(:unix) }}
    with_tempfile("recorded_alias") do |directory|
      _, program = write_program(directory)
      target = File.join(directory, "app")
      File.write(target, "")
      link = File.join(directory, "alias")
      File.symlink(target, link)
      build_incrementally(program, link)
      record = Crystal::LinkRecord.read?(cache_directory_of(program)).should_not be_nil
      record.output_filename.should eq(File.realpath(target))
    end
  end

  context "at the boundary of one public name" do
    it "publishes through an alias and reuses the same destination" do
      pending! "requires POSIX output locks" unless {{ flag?(:unix) }}
      with_tempfile("public_alias") do |directory|
        _, program = write_program(directory)
        output = File.join(directory, "app")
        File.write(output, "")
        link = File.join(directory, "alias")
        File.symlink(output, link)
        build_incrementally(program, link)
        File.symlink?(link).should be_true
        Process.capture(output).should eq("111\n")
        build_incrementally(program, link).compilation_skipped?.should be_true
      end
    end
  end

  context "just past the boundary with two hard links to the product" do
    it "preserves both names until the extra link is removed" do
      pending! "requires POSIX output locks" unless {{ flag?(:unix) }}
      with_tempfile("public_hard_link") do |directory|
        _, first = write_program(directory)
        _, second = write_program(File.join(directory, "other"), HELPER_SOURCE.sub("110", "221"))
        output = File.join(directory, "app")
        other = File.join(directory, "extra")
        build_incrementally(first, output)
        Process.capture(output).should eq("111\n")
        File.link(output, other)
        expect_raises(Crystal::CompilerError, "ambiguous output destination: #{output}") do
          build_incrementally(first, output)
        end
        Process.capture(output).should eq("111\n")
        Process.capture(other).should eq("111\n")
        expect_raises(Crystal::CompilerError, "ambiguous output destination: #{output}") do
          build_incrementally(second, output)
        end
        Process.capture(other).should eq("111\n")
        Process.capture(output).should eq("111\n")
        File.delete(other)
        build_incrementally(first, output).compilation_skipped?.should be_true
        build_incrementally(second, output)
        Process.capture(output).should eq("222\n")
      end
    end
  end
end

# Drive the real object-stage process with its own root, including the
# branch that publishes an executable without writing a link record.
private def link_in_object_stage(program : String, output : String, cache : String) : Process::Result
  compiler = ENV.fetch("CRYSTAL_SPEC_COMPILER_BIN") { File.expand_path(".build/crystal") }
  Process.capture_result(compiler, "build", program, "--prelude=empty", "--no-debug", "--no-cache",
    "--threads", "2", "--stats", "--no-color", "-o", output, env: {"CRYSTAL_CACHE_DIR" => cache})
end

describe "#link_object_files" do
  it "publishes an uncached object-stage product" do
    pending! "requires POSIX output locks" unless {{ flag?(:unix) }}
    with_tempfile("handoff_product") do |directory|
      _, program = write_program(directory)
      output = File.join(directory, "app")
      result = link_in_object_stage(program, output, File.join(directory, "cache"))
      result.status.success?.should be_true, result.error
      result.output.should contain("object stage handoff")
      Process.capture(output).should eq("111\n")
    end
  end

  context "at the boundary of a single destination" do
    it "keeps the final symlink when publishing" do
      pending! "requires POSIX output locks" unless {{ flag?(:unix) }}
      with_tempfile("handoff_alias") do |directory|
        _, program = write_program(directory)
        output = File.join(directory, "app")
        link = File.join(directory, "alias")
        File.write(output, "")
        File.symlink(output, link)
        result = link_in_object_stage(program, link, File.join(directory, "cache"))
        result.status.success?.should be_true, result.error
        result.output.should contain("object stage handoff")
        File.symlink?(link).should be_true
        Process.capture(output).should eq("111\n")
      end
    end
  end

  context "just past the boundary with two hard links" do
    it "refuses to write either name" do
      pending! "requires POSIX output locks" unless {{ flag?(:unix) }}
      with_tempfile("handoff_hard_link") do |directory|
        _, program = write_program(directory)
        output = File.join(directory, "app")
        link = File.join(directory, "other")
        File.write(output, "first")
        File.link(output, link)
        result = link_in_object_stage(program, link, File.join(directory, "cache"))
        result.status.success?.should be_false
        result.status.exit_code.should eq(1)
        result.error.should contain("ambiguous output destination: #{link}")
        File.read(output).should eq("first")
        File.read(link).should eq("first")
      end
    end
  end
end

{% if flag?(:unix) %}
  describe "destination exclusion" do
    it "locks the parent inode for alias paths and follows an uncached writer's final symlink" do
      with_tempfile("linked_destinations") do |directory|
        real = File.join(directory, "real")
        other = File.join(directory, "other")
        Dir.mkdir_p(other)
        _, first = write_program(real)
        _, second = write_program(other, HELPER_SOURCE.sub("110", "221"))
        output = File.join(real, "app")
        build_incrementally(first, output)
        Process.capture(output).should eq("111\n")
        link = File.join(other, "app")
        File.symlink(output, link)
        alias_dir = File.join(directory, "alias")
        File.symlink(real, alias_dir)
        Crystal::LinkRecord.destination(link).should eq(File.realpath(output))
        completed = Channel(Bool).new
        Crystal::LinkRecord.with_output_lock(output) do
          File.open(alias_dir) do |parent|
            expect_raises(IO::Error) { parent.flock_exclusive(blocking: false) }
          end
          spawn do
            compiler = Crystal::Compiler.new
            compiler.prelude = "empty"
            compiler.debug = Crystal::Debug::None
            compiler.compile(Crystal::Compiler::Source.new(second, File.read(second)), link)
            completed.send(true)
          end
          sleep 2.seconds
          Process.capture(output).should eq("111\n")
        end
        completed.receive.should be_true
        Process.capture(output).should eq("222\n")
        File.symlink?(link).should be_true
        kept_the_executable?(build_incrementally(first, output)).should be_false
        Process.capture(output).should eq("111\n")
      end
    end
  end
{% end %}

private def with_built_link_record(case_name : String, &) : Nil
  with_tempfile(case_name, file: __FILE__) do |directory|
    _, program = write_program(directory)
    executable = File.expand_path(File.join(directory, "program"))
    build_incrementally(program, executable)

    cache_directory = cache_directory_of(program)
    record = Crystal::LinkRecord.read?(cache_directory).should_not be_nil
    yield cache_directory, record
  end
end

describe ".write" do
  it "replaces the record with the executable and object stamps from the build" do
    with_built_link_record("link_record_write") do |cache_directory, record|
      Crystal::LinkRecord.write(cache_directory, record.output_filename, record.link_command,
        record.list_of_object_names, [] of String)

      written = Crystal::LinkRecord.read?(cache_directory).should_not be_nil
      written.output_filename.should eq(record.output_filename)
      written.link_command.should eq(record.link_command)
      written.executable_stamp.should eq(record.executable_stamp)
      written.executable_hash.should eq(record.executable_hash)
      written.list_of_object_names.should eq(record.list_of_object_names)
      written.list_of_object_stamps.should eq(record.list_of_object_stamps)
      written.inputs_hash.should eq("")
    end
  end

  context "at the boundary with zero object names" do
    it "writes a record with zero object stamps" do
      with_built_link_record("link_record_write_zero_objects") do |cache_directory, record|
        Crystal::LinkRecord.write(cache_directory, record.output_filename, record.link_command,
          [] of String, [] of String)

        written = Crystal::LinkRecord.read?(cache_directory).should_not be_nil
        written.list_of_object_names.should be_empty
        written.list_of_object_stamps.should be_empty
      end
    end
  end

  context "just past the boundary with one missing object" do
    it "removes the previous record and leaves the record path absent" do
      with_built_link_record("link_record_write_missing_object") do |cache_directory, record|
        object_name = record.list_of_object_names.first
        File.delete(File.expand_path(object_name, cache_directory))

        Crystal::LinkRecord.write(cache_directory, record.output_filename, record.link_command,
          [object_name], [] of String)

        Crystal::LinkRecord.read?(cache_directory).should be_nil
        File.exists?(Crystal::LinkRecord.filename(cache_directory)).should be_false
      end
    end
  end
end

describe ".read?" do
  it "reads the persisted linker inputs for the built executable" do
    with_built_link_record("link_record_read") do |cache_directory, record|
      read = Crystal::LinkRecord.read?(cache_directory).should_not be_nil
      read.output_filename.should eq(record.output_filename)
      read.link_command.should eq(record.link_command)
      read.list_of_object_names.should eq(record.list_of_object_names)
      read.inputs_hash.should eq(record.inputs_hash)
    end
  end

  context "at the boundary with the closing brace as the final byte" do
    it "reads the complete record" do
      with_built_link_record("link_record_read_complete") do |cache_directory, record|
        File.write(Crystal::LinkRecord.filename(cache_directory), record.to_json)

        read = Crystal::LinkRecord.read?(cache_directory).should_not be_nil
        read.to_json.should eq(record.to_json)
      end
    end
  end

  context "just past the boundary with the closing brace removed" do
    it "returns nil for the truncated record" do
      with_built_link_record("link_record_read_truncated") do |cache_directory, record|
        json = record.to_json
        File.write(Crystal::LinkRecord.filename(cache_directory), json.byte_slice(0, json.bytesize - 1))

        Crystal::LinkRecord.read?(cache_directory).should be_nil
      end
    end
  end
end

describe ".bind_inputs" do
  it "binds the emitted input cache to the recorded executable" do
    with_built_link_record("link_record_bind") do |cache_directory, record|
      input_cache = File.join(cache_directory, Crystal::IncrementalCache::CACHE_FILENAME)
      record.inputs_hash = ""
      File.write(Crystal::LinkRecord.filename(cache_directory), record.to_json)

      Crystal::LinkRecord.bind_inputs(cache_directory)

      bound = Crystal::LinkRecord.read?(cache_directory).should_not be_nil
      bound.inputs_hash.should eq(Crystal::IncrementalCache.hash_file(input_cache))
      bound.executable_hash.should eq(record.executable_hash)
    end
  end

  context "at the boundary with a zero-byte input cache file" do
    it "binds the digest of the empty file" do
      with_built_link_record("link_record_bind_empty") do |cache_directory, _record|
        input_cache = File.join(cache_directory, Crystal::IncrementalCache::CACHE_FILENAME)
        File.write(input_cache, "")

        Crystal::LinkRecord.bind_inputs(cache_directory)

        bound = Crystal::LinkRecord.read?(cache_directory).should_not be_nil
        bound.inputs_hash.should eq(Crystal::IncrementalCache.hash_file(input_cache))
      end
    end
  end

  context "just past the boundary with the input cache file missing" do
    it "leaves an unbound record unbound" do
      with_built_link_record("link_record_bind_missing") do |cache_directory, record|
        input_cache = File.join(cache_directory, Crystal::IncrementalCache::CACHE_FILENAME)
        record.inputs_hash = ""
        File.write(Crystal::LinkRecord.filename(cache_directory), record.to_json)
        File.delete(input_cache)

        Crystal::LinkRecord.bind_inputs(cache_directory)

        unbound = Crystal::LinkRecord.read?(cache_directory).should_not be_nil
        unbound.inputs_hash.should eq("")
      end
    end
  end
end

describe "#matches_inputs?" do
  it "matches the digest of the emitted input cache" do
    with_built_link_record("link_record_match_inputs") do |cache_directory, record|
      input_cache = File.join(cache_directory, Crystal::IncrementalCache::CACHE_FILENAME)
      record.matches_inputs?(Crystal::IncrementalCache.hash_file(input_cache)).should be_true
    end
  end

  context "at the boundary with the digest of an empty file" do
    it "accepts the tagged empty-file digest" do
      with_built_link_record("link_record_match_one_byte") do |_cache_directory, record|
        record.inputs_hash = Crystal::IncrementalCache.content_hash("")
        record.matches_inputs?(Crystal::IncrementalCache.content_hash("")).should be_true
      end
    end
  end

  context "just past the boundary with equal empty digests" do
    it "rejects an empty match" do
      with_built_link_record("link_record_match_empty") do |_cache_directory, record|
        record.inputs_hash = ""
        record.matches_inputs?("").should be_false
      end
    end
  end
end

describe "#describes_executable?" do
  context "at the boundary of the recorded path" do
    it "keeps a matching product after reopening the record" do
      with_built_link_record("exact_product") do |directory, link|
        current = Crystal::LinkRecord.read?(directory).should_not be_nil
        current.describes_executable?(directory, link.output_filename).should be_true
      end
    end
  end

  context "just past the boundary of the recorded path" do
    it "rejects a different output path" do
      with_built_link_record("other_product") do |directory, link|
        link.describes_executable?(directory, link.output_filename + "x").should be_false
      end
    end
  end

  it "describes the executable that prints the fixture value" do
    with_built_link_record("link_record_describe_executable") do |cache_directory, record|
      executable = record.output_filename
      record.describes_executable?(cache_directory, executable).should be_true
      Process.capture(executable).should eq("111\n")
    end
  end

  {% if flag?(:unix) %}
    context "at the boundary with owner read and execute permission" do
      it "accepts the executable" do
        with_built_link_record("link_record_describe_owner_execute") do |cache_directory, record|
          File.chmod(record.output_filename, 0o500)
          record.describes_executable?(cache_directory, record.output_filename).should be_true
        end
      end
    end

    context "just past the boundary with the last execute bit cleared" do
      it "rejects the file with its original stamp and contents" do
        with_built_link_record("link_record_describe_no_execute") do |cache_directory, record|
          executable = record.output_filename
          File.chmod(executable, 0o400)

          Crystal::CachedObjectRecord::FileStamp.of?(executable).should eq(record.executable_stamp)
          record.describes_executable?(cache_directory, executable).should be_false
        end
      end
    end
  {% end %}
end

describe ".destination" do
  context "at the boundary of a missing output file" do
    it "retains the requested path before the first link" do
      with_tempdir("destination") do
        Crystal::LinkRecord.destination("app").should eq(File.join(Dir.current, "app"))
      end
    end
  end

  context "just past the boundary with a malformed path" do
    it "rejects an embedded NUL" do
      expect_raises(ArgumentError, "String contains null byte") { Crystal::LinkRecord.destination("app\0extra") }
    end
  end

  it "expands a direct path to the built executable" do
    with_built_link_record("link_record_destination") do |_cache_directory, record|
      executable = record.output_filename
      path = "#{File.dirname(executable)}/./#{File.basename(executable)}"
      Crystal::LinkRecord.destination(path).should eq(executable)
    end
  end

  {% if flag?(:unix) %}
    context "at the boundary with a final symlink whose target exists" do
      it "returns the physical path to the executable" do
        with_built_link_record("link_record_destination_symlink") do |_cache_directory, record|
          executable = record.output_filename
          link = File.join(File.dirname(executable), "output-link")
          File.symlink(executable, link)

          Crystal::LinkRecord.destination(link).should eq(File.realpath(executable))
        end
      end
    end

    context "just past the boundary with the symlink target missing" do
      it "raises File::NotFoundError" do
        with_built_link_record("link_record_destination_dangling") do |_cache_directory, record|
          executable = record.output_filename
          link = File.join(File.dirname(executable), "output-link")
          File.symlink(executable, link)
          File.delete(executable)

          expect_raises(File::NotFoundError, "Error resolving real path: '#{link}'") { Crystal::LinkRecord.destination(link) }
        end
      end
    end
  {% end %}
end

{% if flag?(:unix) %}
  describe "a dangling link at the output path" do
    it "stops a build that writes the executable and leaves a type check alone" do
      pending! "requires POSIX output locks" unless {{ flag?(:unix) }}
      with_tempfile("dangling_output") do |directory|
        _, program = write_program(directory)
        output = File.join(directory, "app")
        target = File.join(directory, "absent")
        File.symlink(target, output)

        compiler = Crystal::Compiler.new
        compiler.incremental = true
        compiler.no_codegen = true
        compiler.prelude = "empty"
        compiler.compile(Crystal::Compiler::Source.new(program, File.read(program)), output)
        compiler.compilation_skipped?.should be_false

        expect_raises(File::NotFoundError, "Error resolving real path: '#{File.realpath(directory)}/app'") do
          build_incrementally(program, File.join(File.realpath(directory), "app"))
        end
        File.symlink?(output).should be_true
        File.exists?(target).should be_false
      end
    end
  end

  describe "output link count" do
    it "accepts one link, refuses two, and links again after the alias is removed" do
      with_tempfile("hard_link_transition") do |directory|
        helper, program = write_program(directory)
        path = File.expand_path(File.join(directory, "app"))
        other = File.join(directory, "other")
        build_incrementally(program, path)
        Process.capture(path).should eq("111\n")
        File.link(path, other)
        File.write(helper, HELPER_SOURCE.sub("110", "221"))
        expect_raises(Crystal::CompilerError, "ambiguous output destination: #{path}") do
          build_incrementally(program, path)
        end
        Process.capture(path).should eq("111\n")
        Process.capture(other).should eq("111\n")
        File.delete(other)
        build_incrementally(program, path).link_skipped?.should be_false
        Process.capture(path).should eq("222\n")
      end
    end
  end
{% end %}
