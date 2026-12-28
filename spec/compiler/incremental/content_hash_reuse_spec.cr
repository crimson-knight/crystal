require "../../spec_helper"
require "../../support/env"

private EMPTY_HELLO_WORLD_FIXTURE = File.read(
  File.join(__DIR__, "..", "..", "compiler-cli", "fixtures", "empty-hello-world.cr")
)

private END_BYTE_PROGRAM_SOURCE = <<-CRYSTAL
  require "primitives"
  require "./value"

  lib LibC
    fun printf(format : UInt8*, ...) : Int32
  end

  class String
    def to_unsafe : UInt8*
      pointerof(@c)
    end
  end

  fun main(argc : Int32, argv : UInt8**) : Int32
    LibC.printf("%d\\n", VALUE)
    0
  end
  CRYSTAL

private MACRO_READ_PROGRAM_SOURCE = <<-CRYSTAL
  require "primitives"

  lib LibC
    fun puts(str : UInt8*) : Int32
  end

  class String
    def to_unsafe : UInt8*
      pointerof(@c)
    end
  end

  TEXT = {{ read_file("message.txt") }}

  fun main(argc : Int32, argv : UInt8**) : Int32
    LibC.puts(TEXT)
    0
  end
  CRYSTAL

# Prints what `read_file?` found for `message.txt`, or `absent`.
private MACRO_READ_NILABLE_PROGRAM_SOURCE = MACRO_READ_PROGRAM_SOURCE.sub(
  %(TEXT = {{ read_file("message.txt") }}),
  %(TEXT = {{ read_file?("message.txt") || "absent" }})
)

# Prints whether `file_exists?` found `flag.txt`.
private MACRO_FILE_EXISTS_PROGRAM_SOURCE = MACRO_READ_PROGRAM_SOURCE.sub(
  %(TEXT = {{ read_file("message.txt") }}),
  %(TEXT = {{ file_exists?("flag.txt") ? "present" : "absent" }})
)

private def build_incremental(program : String, executable : String, *, release : Bool = false,
                              prelude : String = "empty") : Crystal::Compiler
  compiler = Crystal::Compiler.new
  compiler.incremental = true
  compiler.debug = Crystal::Debug::None
  compiler.n_threads = 2
  compiler.prelude = prelude
  compiler.release! if release
  ENV["CRYSTAL_SPEC_COMPILER_FLAGS"]?.try { |flags| compiler.flags.concat(flags.split) }
  compiler.compile(Crystal::Compiler::Source.new(program, File.read(program)), executable)
  compiler
end

# Writes *content* to *filename* and restores its original nanosecond
# modification time, asserting the mtime matches. The access time is set to
# the same instant: `File::Info` does not expose the original access time,
# and no reuse decision reads it.
private def write_preserving_mtime(filename : String, content : String | Bytes) : Nil
  info_before = File.info(filename)
  File.write(filename, content)
  File.utime(info_before.modification_time, info_before.modification_time, filename)
  File.info(filename).modification_time.should eq(info_before.modification_time)
end

private def run_git(directory : String, args : Array(String)) : String
  output = IO::Memory.new
  error = IO::Memory.new
  status = Process.run("git", args, chdir: directory, output: output, error: error)
  unless status.success?
    fail "git #{args.join(" ")} failed (#{status.exit_code}): #{error}"
  end
  output.to_s
end

describe "#compile_configure_program" do
  it "rebuilds on Astra's same-size edit with restored nanosecond mtime (default and release)" do
    [false, true].each do |release|
      with_tempfile("content_hash_astra_#{release}") do |directory|
        Dir.mkdir_p(directory)
        program = File.join(directory, "test.cr")
        executable = File.join(directory, "app")
        File.write(program, EMPTY_HELLO_WORLD_FIXTURE)

        first = build_incremental(program, executable, release: release)
        first.compilation_skipped?.should be_false
        Process.capture(executable).should eq("hello world\n")

        # Sanity: unchanged build skips.
        second = build_incremental(program, executable, release: release)
        second.compilation_skipped?.should be_true
        Process.capture(executable).should eq("hello world\n")

        # Same-size edit ("hello world" -> "HELLO WORLD") with nanosecond mtime restored.
        edited = EMPTY_HELLO_WORLD_FIXTURE.sub("hello world", "HELLO WORLD")
        edited.bytesize.should eq(EMPTY_HELLO_WORLD_FIXTURE.bytesize)
        write_preserving_mtime(program, edited)
        File.size(program).should eq(EMPTY_HELLO_WORLD_FIXTURE.bytesize)

        third = build_incremental(program, executable, release: release)
        third.compilation_skipped?.should be_false
        Process.capture(executable).should eq("HELLO WORLD\n")
      end
    end
  end

  it "rebuilds on a one-byte change at the very end of a file with restored nanosecond mtime" do
    ["1", "0"].each do |parallel_parse|
      with_env("CRYSTAL_PARALLEL_PARSE": parallel_parse) do
        with_tempfile("content_hash_end_byte_p#{parallel_parse}") do |directory|
          Dir.mkdir_p(directory)
          program = File.join(directory, "main.cr")
          value_file = File.join(directory, "value.cr")
          executable = File.join(directory, "app")
          File.write(program, END_BYTE_PROGRAM_SOURCE)
          # No trailing newline: the final byte of the file IS the integer literal.
          initial_value = "VALUE = 1"
          updated_value = "VALUE = 2"
          File.write(value_file, initial_value)

          build_incremental(program, executable).compilation_skipped?.should be_false
          Process.capture(executable).should eq("1\n")

          updated_value.bytesize.should eq(initial_value.bytesize)
          updated_value[0...-1].should eq(initial_value[0...-1])
          updated_value.byte_at(-1).should_not eq(initial_value.byte_at(-1))
          write_preserving_mtime(value_file, updated_value)

          rebuild = build_incremental(program, executable)
          rebuild.compilation_skipped?.should be_false
          Process.capture(executable).should eq("2\n")
        end
      end
    end
  end

  context "at the boundary of a timestamp-only change" do
    it "reuses an unchanged file whose mtime was touched forward or backward" do
      ["1", "0"].each do |parallel_parse|
        with_env("CRYSTAL_PARALLEL_PARSE": parallel_parse) do
          with_tempfile("content_hash_touched_mtime_p#{parallel_parse}") do |directory|
            Dir.mkdir_p(directory)
            program = File.join(directory, "main.cr")
            value_file = File.join(directory, "value.cr")
            executable = File.join(directory, "app")
            File.write(program, END_BYTE_PROGRAM_SOURCE)
            File.write(value_file, "VALUE = 7")

            build_incremental(program, executable).compilation_skipped?.should be_false
            Process.capture(executable).should eq("7\n")

            # Touch dependency forward in time without changing bytes.
            File.touch(value_file, Time.utc + 10.seconds)
            build_incremental(program, executable).compilation_skipped?.should be_true
            Process.capture(executable).should eq("7\n")

            # Touch entry file backward in time without changing bytes.
            File.touch(program, Time.utc - 1.day)
            build_incremental(program, executable).compilation_skipped?.should be_true
            Process.capture(executable).should eq("7\n")
          end
        end
      end
    end
  end

  it "rebuilds after a git checkout of an older revision" do
    with_tempfile("content_hash_git_checkout") do |directory|
      Dir.mkdir_p(directory)
      program = File.join(directory, "test.cr")
      executable = File.join(directory, "app")

      run_git(directory, ["init", "-q"])
      run_git(directory, ["config", "user.email", "spec@example.com"])
      run_git(directory, ["config", "user.name", "Spec"])

      v1_source = EMPTY_HELLO_WORLD_FIXTURE.sub("hello world", "revision 01")
      v2_source = EMPTY_HELLO_WORLD_FIXTURE.sub("hello world", "revision 02")
      v2_source.bytesize.should eq(v1_source.bytesize)

      File.write(program, v1_source)
      run_git(directory, ["add", "test.cr"])
      run_git(directory, ["commit", "-q", "-m", "v1"])
      v1_sha = run_git(directory, ["rev-parse", "HEAD"]).strip

      File.write(program, v2_source)
      run_git(directory, ["add", "test.cr"])
      run_git(directory, ["commit", "-q", "-m", "v2"])
      v2_sha = run_git(directory, ["rev-parse", "HEAD"]).strip

      # Build at v2.
      build_incremental(program, executable).compilation_skipped?.should be_false
      Process.capture(executable).should eq("revision 02\n")
      v2_mtime = File.info(program).modification_time

      # Checkout older revision v1 (even if mtime matches v2).
      run_git(directory, ["checkout", "-q", v1_sha])
      File.utime(v2_mtime, v2_mtime, program)
      rebuild_v1 = build_incremental(program, executable)
      rebuild_v1.compilation_skipped?.should be_false
      Process.capture(executable).should eq("revision 01\n")

      # Checkout back to v2 without touching mtime.
      run_git(directory, ["checkout", "-q", v2_sha])
      rebuild_v2 = build_incremental(program, executable)
      rebuild_v2.compilation_skipped?.should be_false
      Process.capture(executable).should eq("revision 02\n")
    end
  end

  context "just past the boundary with an unusable fingerprint" do
    it "refuses a legacy cache record with an empty or untagged content_hash even when mtime and size match" do
      with_tempfile("content_hash_legacy_cache") do |directory|
        Dir.mkdir_p(directory)
        program = File.join(directory, "test.cr")
        executable = File.join(directory, "app")
        File.write(program, EMPTY_HELLO_WORLD_FIXTURE)

        build_incremental(program, executable).compilation_skipped?.should be_false
        cache_file = File.join(Crystal::CacheDir.instance.directory_for(program), Crystal::IncrementalCache::CACHE_FILENAME)
        original_json = File.read(cache_file)
        original_data = Crystal::IncrementalCacheData.from_json(original_json)
        entry_hash = original_data.file_fingerprints[program].content_hash
        entry_hash.should_not be_empty

        original_data.list_of_source_roots.should eq([program])
        File.write(cache_file, original_json.sub("list_of_source_roots", "legacy_roots"))
        build_incremental(program, executable).compilation_skipped?.should be_false
        build_incremental(program, executable).compilation_skipped?.should be_true

        %w[input_format list_of_requires macro_read_files macro_file_checks macro_program_runs].each do |field|
          damaged = original_json.sub(%("#{field}":), %("lost_#{field}":))
          damaged.should_not eq(original_json)
          expect_raises(JSON::SerializableError, "Missing JSON attribute: #{field}") do
            Crystal::IncrementalCacheData.from_json(damaged)
          end
          File.write(cache_file, damaged)
          build_incremental(program, executable).compilation_skipped?.should be_false
        end
        File.write(cache_file, original_json.sub(Crystal::IncrementalCacheData::INPUT_FORMAT, "unknown"))
        build_incremental(program, executable).compilation_skipped?.should be_false

        # Case 1: empty content_hash (what incremental-9 cold builds wrote).
        File.write(cache_file, original_json.sub(entry_hash, ""))
        build_incremental(program, executable).compilation_skipped?.should be_false

        # Case 2: legacy untagged 32-char MD5 hex.
        fresh_json = File.read(cache_file)
        File.write(cache_file, fresh_json.sub(entry_hash, "d41d8cd98f00b204e9800998ecf8427e"))
        build_incremental(program, executable).compilation_skipped?.should be_false

        # Case 3: single-character mutation in content_hash.
        fresh_json = File.read(cache_file)
        mutated_last = entry_hash[-1] == '0' ? '1' : '0'
        mutated_hash = entry_hash[0...-1] + mutated_last
        File.write(cache_file, fresh_json.sub(entry_hash, mutated_hash))
        build_incremental(program, executable).compilation_skipped?.should be_false

        # Restored valid cache reuses cleanly.
        build_incremental(program, executable).compilation_skipped?.should be_true
      end
    end
  end
end

describe "#interpret_read_file" do
  it "rebuilds when a macro read_file input changes with restored mtime and reuses when only touched" do
    with_tempfile("content_hash_macro_read_file") do |directory|
      Dir.mkdir_p(directory)
      program = File.join(directory, "main.cr")
      message = File.join(directory, "message.txt")
      executable = File.join(directory, "app")
      File.write(program, MACRO_READ_PROGRAM_SOURCE)
      File.write(message, "hello world")

      Dir.cd(directory) do
        build_incremental(program, executable).compilation_skipped?.should be_false
        Process.capture(executable).should eq("hello world\n")

        # Touch only -> reused.
        File.touch(message, Time.utc + 10.seconds)
        build_incremental(program, executable).compilation_skipped?.should be_true
        Process.capture(executable).should eq("hello world\n")

        # Same-size edit with restored mtime -> rebuilt.
        write_preserving_mtime(message, "HELLO WORLD")
        build_incremental(program, executable).compilation_skipped?.should be_false
        Process.capture(executable).should eq("HELLO WORLD\n")
      end
    end
  end

  context "at the boundary between absent and present" do
    it "rebuilds when a file read_file? found goes away, and when one it did not find appears" do
      with_tempfile("content_hash_macro_read_nilable") do |directory|
        Dir.mkdir_p(directory)
        program = File.join(directory, "main.cr")
        executable = File.join(directory, "app")
        message = File.join(directory, "message.txt")
        File.write(program, MACRO_READ_NILABLE_PROGRAM_SOURCE)

        Dir.cd(directory) do
          # Missing at the first build.
          build_incremental(program, executable).compilation_skipped?.should be_false
          Process.capture(executable).should eq("absent\n")
          build_incremental(program, executable).compilation_skipped?.should be_true
          Process.capture(executable).should eq("absent\n")

          # Missing -> present.
          File.write(message, "found")
          build_incremental(program, executable).compilation_skipped?.should be_false
          Process.capture(executable).should eq("found\n")
          build_incremental(program, executable).compilation_skipped?.should be_true
          Process.capture(executable).should eq("found\n")

          # Present -> missing.
          File.delete(message)
          build_incremental(program, executable).compilation_skipped?.should be_false
          Process.capture(executable).should eq("absent\n")
          build_incremental(program, executable).compilation_skipped?.should be_true
          Process.capture(executable).should eq("absent\n")
        end
      end
    end
  end

  context "just past the boundary when a required file disappears" do
    it "reports the missing macro input instead of reusing a binary" do
      with_tempfile("content_hash_required") do |directory|
        Dir.mkdir_p(directory)
        Dir.cd(directory) do
          program = File.join(directory, "main.cr")
          executable = File.join(directory, "app")
          File.write(program, MACRO_READ_PROGRAM_SOURCE)
          File.write("message.txt", "")
          build_incremental(program, executable).compilation_skipped?.should be_false
          Process.capture(executable).should eq("\n")
          File.delete("message.txt")
          expect_raises(Crystal::TypeException, "Error opening file with mode 'r': 'message.txt': No such file or directory") { build_incremental(program, executable) }
        end
      end
    end
  end
end

describe "#record_macro_file_check" do
  it "rebuilds when a file file_exists? checked appears or goes away" do
    with_tempfile("content_hash_macro_file_exists") do |directory|
      Dir.mkdir_p(directory)
      program = File.join(directory, "main.cr")
      executable = File.join(directory, "app")
      flag = File.join(directory, "flag.txt")
      File.write(program, MACRO_FILE_EXISTS_PROGRAM_SOURCE)

      Dir.cd(directory) do
        build_incremental(program, executable).compilation_skipped?.should be_false
        Process.capture(executable).should eq("absent\n")
        build_incremental(program, executable).compilation_skipped?.should be_true
        Process.capture(executable).should eq("absent\n")

        # Missing -> present.
        File.write(flag, "")
        build_incremental(program, executable).compilation_skipped?.should be_false
        Process.capture(executable).should eq("present\n")
        # Content the check never read: a change keeps the build.
        File.write(flag, "other")
        build_incremental(program, executable).compilation_skipped?.should be_true
        Process.capture(executable).should eq("present\n")

        # Present -> missing.
        File.delete(flag)
        build_incremental(program, executable).compilation_skipped?.should be_false
        Process.capture(executable).should eq("absent\n")
        build_incremental(program, executable).compilation_skipped?.should be_true
        Process.capture(executable).should eq("absent\n")
      end
    end
  end
  context "at the boundary of repeated checks" do
    it "retains a repeated negative result" do
      compiler = Crystal::Compiler.new
      compiler.incremental = true
      2.times { compiler.record_macro_file_check("missing", false) }
      compiler.macro_file_checks[File.expand_path("missing")].should be_false
      compiler.macro_read_files.should be_empty
    end
  end

  context "just past the boundary when two checks disagree" do
    it "marks the input as unusable" do
      compiler = Crystal::Compiler.new
      compiler.incremental = true
      compiler.record_macro_file_check("flag", false)
      compiler.record_macro_file_check("flag", true)
      compiler.macro_read_files[File.expand_path("flag")].should eq("")
      compiler.macro_read_files.should_not be_empty
    end
  end
end

describe ".any_file_changed?" do
  it "accepts at exact content/size edges and refuses one step outside" do
    with_tempfile("content_hash_boundaries") do |directory|
      Dir.mkdir_p(directory)

      # Empty file (0 bytes): accepted unchanged/touched, refused at 1 byte.
      empty_file = File.join(directory, "empty.cr")
      File.write(empty_file, "")
      empty_fp = Crystal::IncrementalCache.fingerprint(empty_file)
      empty_fp.byte_size.should eq(0)
      empty_fp.content_hash.should_not be_empty
      fps = {empty_file => empty_fp}

      File.touch(empty_file, Time.utc + 5.seconds)
      Crystal::IncrementalCache.any_file_changed?(fps).should be_false

      write_preserving_mtime(empty_file, "\n")
      Crystal::IncrementalCache.any_file_changed?(fps).should be_true

      # 1-byte file: accepted unchanged/touched, refused on 1-byte flip with restored mtime.
      one_byte_file = File.join(directory, "one.cr")
      File.write(one_byte_file, "a")
      one_fp = Crystal::IncrementalCache.fingerprint(one_byte_file)
      one_fps = {one_byte_file => one_fp}

      File.touch(one_byte_file, Time.utc + 5.seconds)
      Crystal::IncrementalCache.any_file_changed?(one_fps).should be_false

      write_preserving_mtime(one_byte_file, "b")
      Crystal::IncrementalCache.any_file_changed?(one_fps).should be_true

      # First-byte and last-byte edits, plus size +/- 1 byte, all with restored mtime.
      sample = File.join(directory, "sample.cr")
      original_text = "abcdef"
      File.write(sample, original_text)
      sample_fp = Crystal::IncrementalCache.fingerprint(sample)
      sample_fps = {sample => sample_fp}

      Crystal::IncrementalCache.any_file_changed?(sample_fps).should be_false

      # First byte (index 0) changed.
      write_preserving_mtime(sample, "Xbcdef")
      Crystal::IncrementalCache.any_file_changed?(sample_fps).should be_true

      # Last byte (index size - 1) changed.
      write_preserving_mtime(sample, "abcdeX")
      Crystal::IncrementalCache.any_file_changed?(sample_fps).should be_true

      # Size - 1 byte with restored mtime.
      write_preserving_mtime(sample, "abcde")
      Crystal::IncrementalCache.any_file_changed?(sample_fps).should be_true

      # Size + 1 byte with restored mtime.
      write_preserving_mtime(sample, "abcdefg")
      Crystal::IncrementalCache.any_file_changed?(sample_fps).should be_true

      # Restoring exact content with touched mtime is accepted again.
      File.write(sample, original_text)
      File.touch(sample, Time.utc + 15.seconds)
      Crystal::IncrementalCache.any_file_changed?(sample_fps).should be_false

      # Missing file is refused.
      File.delete(sample)
      Crystal::IncrementalCache.any_file_changed?(sample_fps).should be_true
    end
  end

  it "detects single-byte edits across the streaming buffer boundary (64 KiB)" do
    with_tempfile("content_hash_chunk_boundaries") do |directory|
      Dir.mkdir_p(directory)
      buf_size = Crystal::IncrementalCache::HASH_BUFFER_SIZE

      [buf_size - 1_u32, buf_size, buf_size + 1_u32].each do |size|
        path = File.join(directory, "chunk_#{size}.cr")
        bytes = Bytes.new(size, 'a'.ord.to_u8)
        File.write(path, bytes)
        fp = Crystal::IncrementalCache.fingerprint(path)
        fps = {path => fp}

        # Unchanged with touched mtime -> accepted.
        File.touch(path, Time.utc + 5.seconds)
        Crystal::IncrementalCache.any_file_changed?(fps).should be_false

        # Flip byte at index 0, last byte of first chunk (buf_size - 1), and final byte (size - 1).
        [0_u32, buf_size - 1_u32, size - 1_u32].uniq.each do |offset|
          next if offset >= size
          mutated = bytes.dup
          mutated[offset] = 'b'.ord.to_u8
          write_preserving_mtime(path, mutated)
          Crystal::IncrementalCache.any_file_changed?(fps).should be_true
          write_preserving_mtime(path, bytes)
          Crystal::IncrementalCache.any_file_changed?(fps).should be_false
        end
      end
    end
  end

  context "at the boundary for parallel hashing" do
    it "checks every file in the parallel worker batch at the threshold (threshold - 1, threshold, threshold + 1)" do
      with_tempfile("content_hash_parallel_threshold") do |directory|
        Dir.mkdir_p(directory)
        threshold = Crystal::IncrementalCache::PARALLEL_HASH_THRESHOLD

        [threshold - 1, threshold, threshold + 1].each do |count|
          subdir = File.join(directory, "n_#{count}")
          Dir.mkdir_p(subdir)
          fps = {} of String => Crystal::FileFingerprint
          paths = Array.new(count) do |i|
            path = File.join(subdir, "file_#{i}.cr")
            File.write(path, "# file #{i} content\n")
            fps[path] = Crystal::IncrementalCache.fingerprint(path)
            path
          end

          # Every recorded mtime still matches, so all files form one batch:
          # from the threshold on, worker fibers hash it.
          Crystal::IncrementalCache.any_file_changed?(fps, n_threads: UInt32::MAX).should be_false

          # A same-size edit with restored mtime at the first and at the last
          # position of the batch is found; restoring the content reuses again.
          [paths.first, paths.last].each do |path|
            original = File.read(path)
            edited = original.sub("content", "Content")
            edited.bytesize.should eq(original.bytesize)
            write_preserving_mtime(path, edited)
            Crystal::IncrementalCache.any_file_changed?(fps, n_threads: 4).should be_true

            write_preserving_mtime(path, original)
            Crystal::IncrementalCache.any_file_changed?(fps, n_threads: 4).should be_false
          end
        end
      end
    end
  end

  context "just past the boundary with separate mtime groups" do
    it "checks files with touched and with original mtimes across the parallel hashing threshold" do
      with_tempfile("content_hash_parallel_mixed_mtimes") do |directory|
        Dir.mkdir_p(directory)
        threshold = Crystal::IncrementalCache::PARALLEL_HASH_THRESHOLD

        [threshold - 1, threshold, threshold + 8].each do |count|
          subdir = File.join(directory, "n_#{count}")
          Dir.mkdir_p(subdir)
          fps = {} of String => Crystal::FileFingerprint
          paths = Array.new(count) do |i|
            path = File.join(subdir, "file_#{i}.cr")
            File.write(path, "# file #{i} content\n")
            fps[path] = Crystal::IncrementalCache.fingerprint(path)
            path
          end

          # Unchanged with several touched mtimes -> accepted.
          File.touch(paths.first, Time.utc + 5.seconds)
          File.touch(paths.last, Time.utc - 5.seconds)
          Crystal::IncrementalCache.any_file_changed?(fps, n_threads: 4).should be_false

          # Same-size edit with restored mtime in a file whose recorded mtime
          # still matches (the larger group, hashed after the touched files).
          middle_path = paths[count // 2]
          original = File.read(middle_path)
          edited = original.sub("content", "Content")
          edited.bytesize.should eq(original.bytesize)
          write_preserving_mtime(middle_path, edited)
          Crystal::IncrementalCache.any_file_changed?(fps, n_threads: 4).should be_true
        end
      end
    end
  end

  it "refuses reuse when all fingerprints are missing" do
    Crystal::IncrementalCache.any_file_changed?({} of String => Crystal::FileFingerprint).should be_true
  end
end

describe ".content_hash" do
  it "hashes the same text and byte slice identically" do
    Crystal::IncrementalCache.content_hash("abc").should eq(Crystal::IncrementalCache.content_hash("abc".to_slice))
  end

  context "at the boundary with zero bytes" do
    it "has a tagged digest even for an empty input" do
      Crystal::IncrementalCache.content_hash("").should eq(Crystal::IncrementalCache.content_hash(Bytes.empty))
      Crystal::IncrementalCache.content_hash("").should_not be_empty
    end
  end

  context "just past the boundary after adding a single zero byte" do
    it "distinguishes a zero byte from an empty slice" do
      Crystal::IncrementalCache.content_hash("\0").should_not eq(Crystal::IncrementalCache.content_hash(""))
    end
  end
end

private def with_hash_sample(&)
  with_tempfile("hash_sample") do |path|
    File.write(path, "VALUE = 12345\n")
    yield path, Crystal::IncrementalCache.content_hash(File.read(path))
  end
end

describe ".hash_file" do
  it "streams all input with the default buffer" do
    with_hash_sample { |path, digest| Crystal::IncrementalCache.hash_file(path).should eq(digest) }
  end

  context "at the boundary of a one-byte buffer" do
    it "hashes every byte" do
      with_hash_sample { |path, digest| Crystal::IncrementalCache.hash_file(path, Bytes.new(1)).should eq(digest) }
    end
  end

  context "just past the boundary with an empty buffer" do
    it "rejects a zero-length read before opening a stream" do
      with_hash_sample do |path, _|
        expect_raises(ArgumentError, "The hash buffer is empty: a read into it returns no bytes") do
          Crystal::IncrementalCache.hash_file(path, Bytes.empty)
        end
      end
    end
  end
end

describe ".fingerprint" do
  it "records both the digest and the number of bytes read" do
    with_hash_sample do |path, digest|
      fingerprint = Crystal::IncrementalCache.fingerprint(path, Bytes.new(1))
      fingerprint.content_hash.should eq(digest)
      fingerprint.byte_size.should eq(File.size(path))
    end
  end

  context "at the boundary of an empty file" do
    it "distinguishes zero bytes on disk from an empty buffer" do
      with_hash_sample do |path, _|
        File.write(path, "")
        Crystal::IncrementalCache.fingerprint(path, Bytes.new(1)).content_hash.should eq(Crystal::IncrementalCache.content_hash(""))
      end
    end
  end

  context "just past the boundary with an empty buffer" do
    it "rejects the buffer on a nonempty file" do
      with_hash_sample do |path, _|
        expect_raises(ArgumentError, "The hash buffer is empty: a read into it returns no bytes") do
          Crystal::IncrementalCache.fingerprint(path, Bytes.empty)
        end
      end
    end
  end
end

describe ".changed_files" do
  it "decides IncrementalCache.changed_files by content hash rather than mtime" do
    with_tempfile("content_hash_changed_files") do |directory|
      Dir.mkdir_p(directory)
      touched = File.join(directory, "touched.cr")
      edited = File.join(directory, "edited.cr")
      removed = File.join(directory, "removed.cr")
      added = File.join(directory, "added.cr")

      File.write(touched, "VALUE_T = 1\n")
      File.write(edited, "VALUE_E = 1\n")
      File.write(removed, "VALUE_R = 1\n")

      fps = {
        touched => Crystal::IncrementalCache.fingerprint(touched),
        edited  => Crystal::IncrementalCache.fingerprint(edited),
        removed => Crystal::IncrementalCache.fingerprint(removed),
      }
      old_data = Crystal::IncrementalCacheData.new("1.0", "host", [] of String, "empty", fps)

      # Touch `touched`, same-size edit with restored mtime on `edited`, add `added`, omit `removed`.
      File.touch(touched, Time.utc + 10.seconds)
      write_preserving_mtime(edited, "VALUE_E = 2\n")
      File.write(added, "VALUE_A = 1\n")

      changed = Crystal::IncrementalCache.changed_files(old_data, Set{touched, edited, added})
      changed.includes?(touched).should be_false
      changed.includes?(edited).should be_true
      changed.includes?(added).should be_true
      changed.includes?(removed).should be_true
    end
  end

  context "at the boundary of a matching precomputed digest" do
    it "uses the bytes already parsed" do
      with_hash_sample do |path, digest|
        data = Crystal::IncrementalCacheData.new("1.0", "host", [] of String, "empty", {path => Crystal::IncrementalCache.fingerprint(path)})
        bytes = File.size(path).to_u32
        File.delete(path)
        Crystal::IncrementalCache.changed_files(data, Set{path}, {path => {digest, bytes}}).should be_empty
      end
    end
  end

  context "just past the boundary when the byte count differs by one" do
    it "rejects the precomputed pair" do
      with_hash_sample do |path, digest|
        data = Crystal::IncrementalCacheData.new("1.0", "host", [] of String, "empty", {path => Crystal::IncrementalCache.fingerprint(path)})
        Crystal::IncrementalCache.changed_files(data, Set{path}, {path => {digest, File.size(path).to_u32 + 1_u32}}).should_not be_empty
      end
    end
  end
end

describe Crystal::FileFingerprint do
  it "accepts the last unsigned byte count and rejects overflow, negative and missing counts" do
    fingerprint = Crystal::FileFingerprint.new("input", -1_i64, "hash", UInt64::MAX)
    encoded = fingerprint.to_json
    Crystal::FileFingerprint.from_json(encoded).should eq(fingerprint)
    expect_raises(JSON::SerializableError, "Can't read UInt64") do
      Crystal::FileFingerprint.from_json(encoded.sub("18446744073709551615", "18446744073709551616"))
    end
    expect_raises(JSON::SerializableError, "Can't read UInt64") do
      Crystal::FileFingerprint.from_json(encoded.sub("18446744073709551615", "-1"))
    end
    expect_raises(JSON::SerializableError, "Missing JSON attribute: byte_size") do
      Crystal::FileFingerprint.from_json(encoded.sub("byte_size", "other"))
    end
  end
end

describe "#initial_string_pool_capacity" do
  it "applies the current cache's bounded hint before parsing the first source" do
    with_tempfile("pool_hints") do |directory|
      Dir.mkdir_p(directory)
      path = File.join(directory, "main.cr")
      executable = File.join(directory, "app")
      File.write(path, EMPTY_HELLO_WORLD_FIXTURE)
      compiler = build_incremental(path, executable)
      cache = File.join(Crystal::CacheDir.instance.directory_for(path), Crystal::IncrementalCache::CACHE_FILENAME)
      original = File.read(cache)
      source = Crystal::Compiler::Source.new(path, EMPTY_HELLO_WORLD_FIXTURE)
      default_capacity = Crystal::Program.new.string_pool.@capacity.to_u32
      {
              8_u32 => default_capacity,
              9_u32 => 16_u32,
        799_999_u32 => 1_048_576_u32,
        800_000_u32 => 1_048_576_u32,
        800_001_u32 => 1_048_576_u32,
        UInt32::MAX => 1_048_576_u32,
      }.each do |count, expected_capacity|
        encoded = original.sub(/"string_pool_capacity":\d+/, %("string_pool_capacity":#{count}))
        data = Crystal::IncrementalCacheData.from_json(encoded)
        data.allocation_hints.try(&.string_pool_capacity).should eq(count)
        File.write(cache, encoded)
        # Simulate a completed build with that allocation hint. Keep the
        # association valid so the test reaches the pool and the early hit.
        Crystal::LinkRecord.bind_inputs(File.dirname(cache))
        compiler.compile_configure_program(source, executable) do |program|
          program.string_pool.@capacity.to_u32.should eq(expected_capacity)
        end
        compiler.compilation_skipped?.should be_true
      end
    end
  end

  context "at the boundary of the default and maximum sizes" do
    it "adds headroom up to one million slots" do
      Crystal::AllocationHints.new.initial_string_pool_capacity.should eq(8_u32)
      Crystal::AllocationHints.new(8_u32).initial_string_pool_capacity.should eq(8_u32)
      Crystal::AllocationHints.new(9_u32).initial_string_pool_capacity.should eq(11_u32)
      Crystal::AllocationHints.new(799_999_u32).initial_string_pool_capacity.should eq(999_998_u32)
      Crystal::AllocationHints.new(800_000_u32).initial_string_pool_capacity.should eq(1_000_000_u32)
    end
  end

  context "just past the boundary of the maximum size" do
    it "bounds the count before multiplying" do
      Crystal::AllocationHints.new(800_001_u32).initial_string_pool_capacity.should eq(1_000_000_u32)
      Crystal::AllocationHints.new(UInt32::MAX).initial_string_pool_capacity.should eq(1_000_000_u32)
    end

    it "rejects a capacity outside the unsigned representation before allocation" do
      encoded = Crystal::AllocationHints.new(UInt32::MAX).to_json
      expect_raises(JSON::SerializableError, "Can't read UInt32") do
        Crystal::AllocationHints.from_json(encoded.sub("4294967295", "4294967296"))
      end
    end
  end
end

describe Crystal::AllocationHints do
  it "treats missing hints as zero and round trips the largest collection and aggregate counts" do
    Crystal::AllocationHints.from_json("{}").should eq(Crystal::AllocationHints.new)
    hints = Crystal::AllocationHints.new(UInt32::MAX, UInt32::MAX, UInt32::MAX, UInt64::MAX, UInt32::MAX)
    Crystal::AllocationHints.from_json(hints.to_json).should eq(hints)
  end

  it "rejects each negative or overflowing count independently" do
    zero = Crystal::AllocationHints.new.to_json
    %w[string_pool_capacity unions_capacity total_types_count module_count].each do |key|
      {"-1", "4294967296"}.each do |invalid|
        expect_raises(JSON::SerializableError, "Can't read UInt32") do
          Crystal::AllocationHints.from_json(zero.sub(%("#{key}":0), %("#{key}":#{invalid})))
        end
      end
    end
    {"-1", "18446744073709551616"}.each do |invalid|
      expect_raises(JSON::SerializableError, "Can't read UInt64") do
        Crystal::AllocationHints.from_json(zero.sub(%("total_defs_count":0), %("total_defs_count":#{invalid})))
      end
    end
  end
end

describe ".load" do
  it "loads a current record with explicitly empty observation sets" do
    with_tempfile("current_cache") do |directory|
      record = Crystal::IncrementalCacheData.new("version", "host", [] of String, "empty", {} of String => Crystal::FileFingerprint)
      Crystal::IncrementalCache.save(directory, record)
      saved = Crystal::IncrementalCache.load(directory, "version", "host", [] of String, "empty") || fail "missing cache"
      saved.macro_program_runs.should be_empty
      saved.macro_read_files.should be_empty
      saved.macro_file_checks.should be_empty
    end
  end

  context "at the boundary of one recorded observation" do
    it "distinguishes an absent input from missing evidence" do
      with_tempfile("one_read") do |directory|
        reads = {"absent" => nil} of String => String?
        record = Crystal::IncrementalCacheData.new("version", "host", [] of String, "empty",
          {} of String => Crystal::FileFingerprint)
        record.macro_read_files["absent"] = reads["absent"]
        record.macro_program_inputs.direct_evidence.observe(Crystal::DirectMacroEvidence::Kind::Read, "absent", nil)
        Crystal::IncrementalCache.save(directory, record)
        saved = Crystal::IncrementalCache.load(directory, "version", "host", [] of String, "empty") || fail "missing cache"
        saved.macro_read_files.has_key?("absent").should be_true
        saved.macro_read_files["absent"].should be_nil
      end
    end
  end

  context "just past the boundary with a missing or different input format" do
    it "refuses to load either record" do
      with_tempfile("other_format") do |directory|
        Dir.mkdir_p(directory)
        path = File.join(directory, Crystal::IncrementalCache::CACHE_FILENAME)
        record = Crystal::IncrementalCacheData.new("version", "host", [] of String, "empty", {} of String => Crystal::FileFingerprint)
        File.write(path, record.to_json.sub("input_format", "absent"))
        Crystal::IncrementalCache.load(directory, "version", "host", [] of String, "empty").should be_nil
        File.write(path, record.to_json.sub(Crystal::IncrementalCacheData::INPUT_FORMAT, "other"))
        Crystal::IncrementalCache.load(directory, "version", "host", [] of String, "empty").should be_nil
      end
    end
  end
end

describe "executable evidence" do
  it "requires the inputs belonging to this link after a restored-time edit" do
    with_tempfile("mismatched_generation") do |directory|
      Dir.mkdir_p(directory)
      source = File.join(directory, "test.cr")
      output = File.join(directory, "app")
      File.write(source, EMPTY_HELLO_WORLD_FIXTURE)
      build_incremental(source, output).compilation_skipped?.should be_false
      cache = File.join(Crystal::CacheDir.instance.directory_for(source), Crystal::IncrementalCache::CACHE_FILENAME)
      earlier = File.read(cache)
      Process.capture(output).should eq("hello world\n")
      write_preserving_mtime(source, EMPTY_HELLO_WORLD_FIXTURE.sub("hello world", "HELLO WORLD"))
      build_incremental(source, output).compilation_skipped?.should be_false
      Process.capture(output).should eq("HELLO WORLD\n")
      File.write(cache, earlier)
      write_preserving_mtime(source, EMPTY_HELLO_WORLD_FIXTURE)
      build_incremental(source, output).compilation_skipped?.should be_false
      Process.capture(output).should eq("hello world\n")
      build_incremental(source, output).compilation_skipped?.should be_true
    end
  end

  it "repairs changed executable bytes with the same size and timestamp" do
    with_tempfile("replaced_executable") do |directory|
      Dir.mkdir_p(directory)
      source = File.join(directory, "test.cr")
      output = File.join(directory, "app")
      File.write(source, EMPTY_HELLO_WORLD_FIXTURE)
      build_incremental(source, output).compilation_skipped?.should be_false
      original = File.read(output)
      damaged = original.sub("hello world", "HELLO WORLD")
      damaged.should_not eq(original)
      damaged.bytesize.should eq(original.bytesize)
      write_preserving_mtime(output, damaged)
      rebuilt = build_incremental(source, output)
      rebuilt.compilation_skipped?.should be_false
      rebuilt.link_skipped?.should be_false
      Process.capture(output).should eq("hello world\n")
      build_incremental(source, output).compilation_skipped?.should be_true
    end
  end

  it "distinguishes unset, empty and changed macro environment values" do
    with_tempfile("macro_environment") do |directory|
      Dir.mkdir_p(directory)
      source = File.join(directory, "test.cr")
      output = File.join(directory, "app")
      File.write(source, MACRO_READ_PROGRAM_SOURCE.sub(%(read_file("message.txt")), %(env("CRYSTAL_TEST_427") || "absent")))
      {nil, "", "A", "B", nil}.each do |value|
        with_env("CRYSTAL_TEST_427": value) do
          build_incremental(source, output).compilation_skipped?.should be_false
          Process.capture(output).should eq("#{value || "absent"}\n")
          build_incremental(source, output).compilation_skipped?.should be_true
        end
      end
    end
  end

  it "checks every decision during a watch cycle" do
    with_tempfile("watch_cycle") do |directory|
      Dir.mkdir_p(directory)
      source = File.join(directory, "test.cr")
      output = File.join(directory, "app")
      File.write(source, EMPTY_HELLO_WORLD_FIXTURE)
      compiler = build_incremental(source, output)
      compiler.compilation_skipped?.should be_false
      Process.capture(output).should eq("hello world\n")
      File.touch(source, Time.utc + 1.hour)
      [{"hello world", true}, {"HELLO WORLD", false}, {"hello world", false}, {"hello world", true}].each do |text, skipped|
        unless skipped
          write_preserving_mtime(source, EMPTY_HELLO_WORLD_FIXTURE.sub("hello world", text))
        end
        compiler.compile(Crystal::Compiler::Source.new(source, File.read(source)), output)
        compiler.compilation_skipped?.should eq(skipped)
        Process.capture(output).should eq("#{text}\n")
      end
    end
  end
end

describe ".environment_value" do
  it "reads the requested variable" do
    with_env("TEST_EVIDENCE": "A") { Crystal::Config.environment_value("TEST_EVIDENCE").should eq("A") }
  end
  context "at the boundary with an empty value" do
    it "keeps the exact value" do
      with_env("TEST_EVIDENCE": "") { Crystal::Config.environment_value("TEST_EVIDENCE").should eq("") }
    end
  end
  context "just past the boundary with an absent value" do
    it "keeps the exact value" do
      with_env("TEST_EVIDENCE": nil) { Crystal::Config.environment_value("TEST_EVIDENCE").should be_nil }
    end
  end
end

describe "#inputs_match?" do
  it "accepts one supplied empty source" do
    source = "virtual.cr"
    hash = Crystal::IncrementalCache.content_hash("")
    record = Crystal::IncrementalCacheData.new("version", "host", [] of String, "empty",
      {source => Crystal::FileFingerprint.new(source, 0_i64, hash, 0_u64)},
      build_shape_identity: "shape", list_of_source_roots: [source], list_of_root_hashes: [hash])
    digests = {source => {hash, 0_u32}}
    record.inputs_match?(Crystal::Program.new, [source], [hash], digests, "shape", 1_u32).should be_true
  end
  context "at the boundary with two workers" do
    it "requires current ordered digests" do
      source = "virtual.cr"
      hash = Crystal::IncrementalCache.content_hash("")
      record = Crystal::IncrementalCacheData.new("version", "host", [] of String, "empty",
        {source => Crystal::FileFingerprint.new(source, 0_i64, hash, 0_u64)},
        build_shape_identity: "shape", list_of_source_roots: [source], list_of_root_hashes: [hash])
      digests = {source => {hash, 0_u32}}
      record.inputs_match?(Crystal::Program.new, [source], [hash], digests, "shape", 2_u32).should be_true
    end
  end
  context "just past the boundary with a missing hash" do
    it "requires current ordered digests" do
      source = "virtual.cr"
      hash = Crystal::IncrementalCache.content_hash("")
      record = Crystal::IncrementalCacheData.new("version", "host", [] of String, "empty",
        {source => Crystal::FileFingerprint.new(source, 0_i64, hash, 0_u64)},
        build_shape_identity: "shape", list_of_source_roots: [source], list_of_root_hashes: [hash])
      digests = {source => {hash, 0_u32}}
      record.inputs_match?(Crystal::Program.new, [source], [] of String, digests, "shape", 1_u32).should be_false
    end
  end
end

describe ".save" do
  it "writes current records" do
    with_tempdir("record") do
      record = Crystal::IncrementalCacheData.new("1", "host", [] of String, "none", {} of String => Crystal::FileFingerprint)
      Crystal::IncrementalCache.save(".", record)
      Crystal::IncrementalCache.load(".", "1", "host", [] of String, "none").should_not be_nil
    end
  end
  context "at the boundary of a pending write" do
    it "keeps the record consistent" do
      with_tempdir("record") do
        record = Crystal::IncrementalCacheData.new("1", "host", [] of String, "none", {} of String => Crystal::FileFingerprint)
        Crystal::IncrementalCache.save(".", record)
        Crystal::IncrementalCache.save(".", record, "pending")
        File.read("pending").should eq(record.to_json)
      end
    end
  end
  context "just past the boundary of another compiler version" do
    it "keeps the record consistent" do
      with_tempdir("record") do
        record = Crystal::IncrementalCacheData.new("1", "host", [] of String, "none", {} of String => Crystal::FileFingerprint)
        Crystal::IncrementalCache.save(".", record)
        Crystal::IncrementalCache.load(".", "2", "host", [] of String, "none").should be_nil
      end
    end
  end
end

describe ".atomic_write" do
  it "replaces the previous contents" do
    with_tempdir("record") do
      Crystal::IncrementalCache.atomic_write("output", "a")
      Crystal::IncrementalCache.atomic_write("output", "b")
      File.read("output").should eq("b")
    end
  end
  context "at the boundary of empty bytes" do
    it "keeps the record consistent" do
      with_tempdir("record") do
        Crystal::IncrementalCache.atomic_write("output", "a")
        Crystal::IncrementalCache.atomic_write("output", "")
        File.read("output").should eq("")
      end
    end
  end
  context "just past the boundary of an unavailable directory" do
    it "keeps the record consistent" do
      with_tempdir("record") do
        Crystal::IncrementalCache.atomic_write("output", "a")
        expect_raises(File::Error, "Error opening file with mode 'w': 'output/inside.") do
          Crystal::IncrementalCache.atomic_write("output/inside", "b")
        end
        File.read("output").should eq("a")
      end
    end
  end
end

describe ".snapshot_hash" do
  it "hashes the whole descriptor" do
    with_tempdir("record") do
      File.write("snapshot", "a")
      File.open("snapshot") do |file|
        Crystal::IncrementalCache.snapshot_hash(file).should eq(Crystal::IncrementalCache.content_hash("a"))
        file.pos.should eq(0)
      end
    end
  end
  context "at the boundary after reading one byte" do
    it "keeps the record consistent" do
      with_tempdir("record") do
        File.write("snapshot", "a")
        File.open("snapshot") do |file|
          file.read_string(1).should eq("a")
          Crystal::IncrementalCache.snapshot_hash(file).should eq(Crystal::IncrementalCache.content_hash("a"))
          file.pos.should eq(1)
        end
      end
    end
  end
  context "just past the boundary of a replacement" do
    it "keeps the record consistent" do
      with_tempdir("record") do
        File.write("snapshot", "a")
        File.open("snapshot") do |file|
          Crystal::IncrementalCache.atomic_write("snapshot", "b")
          Crystal::IncrementalCache.snapshot_hash(file).should_not eq(Crystal::IncrementalCache.hash_file("snapshot"))
        end
      end
    end
  end
end

describe "effective source bytes" do
  it "uses required source overrides in both parsing modes and returns to disk" do
    {"0", "1"}.each do |parallel|
      with_env("CRYSTAL_PARALLEL_PARSE": parallel) do
        with_tempfile("editor_source") do |directory|
          Dir.mkdir_p(directory)
          path = File.join(directory, "main.cr")
          helper = File.join(directory, "value.cr")
          output = File.join(directory, "app")
          File.write(path, END_BYTE_PROGRAM_SOURCE)
          File.write(helper, "VALUE = 1")
          compiler = build_incremental(path, output)
          Process.capture(output).should eq("1\n")
          {2_u8, 3_u8}.each do |value|
            compiler.compile_configure_program(Crystal::Compiler::Source.new(path, File.read(path)), output) do |program|
              program.source_overrides = {helper => "VALUE = #{value}"}
            end
            compiler.compilation_skipped?.should be_false
            Process.capture(output).should eq("#{value}\n")
            File.read(helper).should eq("VALUE = 1")
          end
          build_incremental(path, output).compilation_skipped?.should be_false
          Process.capture(output).should eq("1\n")
          build_incremental(path, output).compilation_skipped?.should be_true
        end
      end
    end
  end
end
