require "./spec_helper"
require "json"

# Builds with persisted type inference on (`CRYSTAL_INFER_PERSIST=1`): every
# build is a fresh compiler process that loads the snapshot the build before
# wrote to the cache folder. Verification is on: a build that reuses the
# loaded program also types the program from scratch and fails when the two
# differ.
private class InferPersistProject
  getter directory : String

  def initialize(@directory : String)
    Dir.mkdir_p(@directory)
  end

  def write(name : String, text : String) : Nil
    path = File.join(@directory, name)
    Dir.mkdir_p(File.dirname(path))
    File.write(path, text)
  end

  def report_filename : String
    File.join(@directory, "report.json")
  end

  def cache_directory : String
    File.join(@directory, "cache")
  end

  # The snapshot files in the cache folder.
  def list_of_snapshots : Array(String)
    Dir.glob(File.join(cache_directory, "**", "infer_program.bin"))
  end

  # Builds `main.cr` and returns the build result, what the program printed
  # (or `nil` when the build failed) and the report of the type-inference
  # decision.
  def build(extra_env = {} of String => String) : {Process::Result, String?, JSON::Any}
    File.delete?(report_filename)
    env = {
      "CRYSTAL_CACHE_DIR"          => cache_directory,
      "CRYSTAL_INFER_PERSIST"      => "1",
      "CRYSTAL_INFER_REUSE_VERIFY" => "1",
      "CRYSTAL_INFER_REUSE_REPORT" => report_filename,
    }
    env.merge!(extra_env)
    result = capture_result_within([crystal, "build", "--incremental", "main.cr", "-o", "app"], env: env, chdir: @directory)
    report = JSON.parse(File.exists?(report_filename) ? File.read(report_filename) : "{}")
    printed = result.status.success? ? Process.capture_result(File.join(@directory, "app")).output : nil
    {result, printed, report}
  end
end

private HELPER = <<-CRYSTAL
  module Helper
    def self.value : Int32
      1
    end
  end

  CRYSTAL

private MAIN = <<-CRYSTAL
  require "./helper"

  class Counter
    @count : Int32 = 0

    def count : Int32
      @count
    end

    def greet(name : String) : String
      "Hello \#{name}"
    end

    def total : Int32
      Helper.value + 10
    end
  end

  counter = Counter.new
  puts counter.greet("world")
  puts counter.total
  puts counter.count

  CRYSTAL

# A fresh type check may follow a successful snapshot load. Require the
# load duration and the reason on both changed versions of the symbol.
private record LoadedSymbolEdit, snapshot_load_seconds : Float64, reason : String do
  include JSON::Serializable
end

# Use the original source path with an empty cache and a separate output.
private def cold_symbol_build(project : InferPersistProject, label : String) : {Process::Result, String?}
  with_tempfile("infer-persist-symbol-#{label}") do |directory|
    Dir.mkdir_p(directory)
    executable = File.join(directory, "cold")
    env = {"CRYSTAL_CACHE_DIR" => File.join(directory, "cache")}
    result = capture_result_within([crystal, "build", "main.cr", "-o", executable], env: env, chdir: project.directory)
    printed = result.status.success? ? Process.capture(executable) : nil
    {result, printed}
  end
end

private def with_project(name, &)
  with_tempfile(name) do |directory|
    project = InferPersistProject.new(directory)
    project.write("helper.cr", HELPER)
    project.write("main.cr", MAIN)
    yield project
  end
end

private def expect_build(project, expected_output, reused : Bool, extra_env = {} of String => String)
  result, printed, report = project.build(extra_env)
  result.should be_success
  printed.should eq(expected_output)
  report["reused"].as_bool.should eq(reused)
  if reused
    report["verify_differences"].as_i.should eq(0)
    report["snapshot_load_seconds"].as_f.should be > 0
  end
  report
end

# Replaces the header of the snapshot with what *block* makes of it.
private def rewrite_header(filename : String, & : JSON::Any -> String) : Nil
  bytes = File.read(filename).to_slice
  magic = 8
  size = IO::ByteFormat::LittleEndian.decode(UInt32, bytes[magic, 4])
  header = JSON.parse(String.new(bytes[magic + 4, size]))
  new_header = yield header
  File.open(filename, "w") do |file|
    file.write(bytes[0, magic])
    file.write_bytes(new_header.bytesize.to_u32, IO::ByteFormat::LittleEndian)
    file.write(new_header.to_slice)
    file.write(bytes[(magic + 4 + size)..])
  end
end

describe "`crystal build --incremental` with persisted type inference (CRYSTAL_INFER_PERSIST=1)" do
  it "loads the saved program for a multiline quoted symbol edit, reversal and body change" do
    with_project("infer-persist-symbol") do |project|
      # Keep the method immediately below the symbol unused. A call to it
      # can independently force a fresh check and hide the stale value.
      before = <<-CRYSTAL
        class Runner
          puts :"a
            # one"
          def spare(x : Int32) : Int32
            1
          end

          def other : Int32
            1
          end
        end

        puts Runner.new.other

        CRYSTAL
      after = before.sub("# one", "# two")
      project.write("main.cr", before)
      expect_build(project, "a\n    # one\n1\n", reused: false)
      project.list_of_snapshots.size.should eq(1_u8)

      # Bypass the link record while keeping the previous typed program.
      { {after, "two"}, {before, "one"} }.each do |source, word|
        File.delete(File.join(project.directory, "app"))
        project.write("main.cr", source)
        cold, printed = cold_symbol_build(project, word)
        cold.should be_success
        expected = "a\n    # #{word}\n1\n"
        printed.should eq(expected)
        expect_build(project, expected, reused: false)
        decision = LoadedSymbolEdit.from_json(File.read(project.report_filename))
        decision.snapshot_load_seconds.should be > 0.0
        decision.reason.should contain("main.cr:3 changed outside a method body")
      end

      project.write("main.cr", before.sub("def other : Int32\n    1", "def other : Int32\n    2"))
      expect_build(project, "a\n    # one\n2\n", reused: true)
    end
  end

  it "reports the line after a saved multiline quoted symbol and recovers the snapshot" do
    with_project("infer-persist-symbol-error") do |project|
      before = "puts :\"a\nb\"\nputs __LINE__\n"
      project.write("main.cr", before)
      expect_build(project, "a\nb\n3\n", reused: false)
      executable = File.join(project.directory, "app")
      File.delete(executable)
      expect_build(project, "a\nb\n3\n", reused: true)

      project.write("main.cr", before.sub("puts __LINE__", "MissingSymbolType"))
      failed, printed, _ = project.build
      cold, cold_output = cold_symbol_build(project, "invalid")
      cold.status.exit_code.should eq(1_u8)
      cold.error.should contain("In main.cr:3:1")
      cold.error.should contain("Error: undefined constant MissingSymbolType")
      cold_output.should be_nil
      failed.status.exit_code.should eq(1_u8)
      failed.error.should eq(cold.error)
      printed.should be_nil
      Process.capture(executable).should eq("a\nb\n3\n")

      File.delete(executable)
      project.write("main.cr", before)
      expect_build(project, "a\nb\n3\n", reused: true)
    end
  end

  it "loads the typed program in a fresh process and re-types an edited body" do
    with_project("infer-persist-body") do |project|
      report = expect_build(project, "Hello world\n11\n0\n", reused: false)
      report["reason"].as_s.should contain("no snapshot")
      project.list_of_snapshots.size.should eq(1)

      project.write("main.cr", MAIN.sub(%("Hello \#{name}"), %("Hi \#{name}")))
      report = expect_build(project, "Hi world\n11\n0\n", reused: true)
      report["retyped_instances"].as_i.should eq(1)

      # The build that reused wrote the snapshot again: the restore re-types
      # against the edited text, and so does an edit in another file.
      project.write("main.cr", MAIN)
      expect_build(project, "Hello world\n11\n0\n", reused: true)
      project.write("helper.cr", HELPER.sub("    1\n", "    5\n"))
      expect_build(project, "Hello world\n15\n0\n", reused: true)
    end
  end

  it "types a statement after the end of an added or removed method afresh" do
    with_project("infer-persist-shared-line") do |project|
      main = "class Runner\n  def other\n    1\n  end\nend\nputs 11\n"
      added = main.sub("  def other", "  def spare : Int32\n    1\n  end; puts 7\n\n  def other")
      project.write("main.cr", main)
      expect_build(project, "11\n", reused: false)

      project.write("main.cr", added)
      expect_build(project, "7\n11\n", reused: false)

      project.write("main.cr", main)
      expect_build(project, "11\n", reused: false)
    end
  end

  it "adds a method an edited body calls, and types a new class fresh" do
    with_project("infer-persist-new-method") do |project|
      expect_build(project, "Hello world\n11\n0\n", reused: false)
      added = MAIN.sub("  def total : Int32\n    Helper.value + 10\n", "  def bonus : Int32\n    5\n  end\n\n  def total : Int32\n    Helper.value + 10 + bonus\n")
      project.write("main.cr", added)
      report = expect_build(project, "Hello world\n16\n0\n", reused: true)
      report["added_methods"].as_i.should eq(1)

      project.write("main.cr", added + "class Other\nend\nputs Other.new.is_a?(Other)\n")
      report = expect_build(project, "Hello world\n16\n0\ntrue\n", reused: false)
      report["reason"].as_s.should contain("outside a method body")

      # The fresh build wrote a new snapshot.
      project.write("main.cr", (added + "class Other\nend\nputs Other.new.is_a?(Other)\n").sub("    5\n", "    6\n"))
      expect_build(project, "Hello world\n17\n0\ntrue\n", reused: true)
    end
  end

  it "verifies removal of an original method from a saved program" do
    with_project("infer-persist-original-remove") do |project|
      main = "class Runner\n  def configure; 3; end\n  def other; 1; end\nend\nputs 11\n"
      project.write("main.cr", main)
      expect_build(project, "11\n", reused: false)
      project.write("main.cr", main.sub("  def configure; 3; end\n", ""))
      expect_build(project, "11\n", reused: true)
    end
  end

  it "types the program fresh when the snapshot is damaged" do
    with_project("infer-persist-corrupt") do |project|
      expect_build(project, "Hello world\n11\n0\n", reused: false)
      snapshot = project.list_of_snapshots.first
      bytes = File.read(snapshot).to_slice
      File.write(snapshot, bytes[0, bytes.size // 2])
      project.write("main.cr", MAIN.sub(%("Hello \#{name}"), %("Hi \#{name}")))
      report = expect_build(project, "Hi world\n11\n0\n", reused: false)
      report["reason"].as_s.should contain("could not be read")

      File.write(snapshot, "not a snapshot at all")
      project.write("main.cr", MAIN)
      report = expect_build(project, "Hello world\n11\n0\n", reused: false)
      report["reason"].as_s.should contain("not a snapshot file")
    end
  end

  it "types the program fresh for a snapshot from another compiler build" do
    with_project("infer-persist-compiler") do |project|
      expect_build(project, "Hello world\n11\n0\n", reused: false)
      rewrite_header(project.list_of_snapshots.first) do |header|
        hash = header.as_h.dup
        hash["compiler_identity"] = JSON::Any.new("another-compiler")
        hash.to_json
      end
      project.write("main.cr", MAIN.sub(%("Hello \#{name}"), %("Hi \#{name}")))
      report = expect_build(project, "Hi world\n11\n0\n", reused: false)
      report["reason"].as_s.should contain("another compiler build")
    end
  end

  it "types the program fresh when the compiler environment changes" do
    with_project("infer-persist-env") do |project|
      expect_build(project, "Hello world\n11\n0\n", reused: false)
      project.write("main.cr", MAIN.sub(%("Hello \#{name}"), %("Hi \#{name}")))
      report = expect_build(project, "Hi world\n11\n0\n", reused: false, extra_env: {"CRYSTAL_INFER_PERSIST_SPEC_SETTING" => "1"})
      report["reason"].as_s.should contain("environment differs")
    end
  end

  it "types the program fresh when a require finds other files" do
    with_project("infer-persist-require") do |project|
      project.write("parts/one.cr", "ONE = 1\n")
      project.write("main.cr", %(require "./parts/*"\n) + MAIN + "puts ONE\n")
      expect_build(project, "Hello world\n11\n0\n1\n", reused: false)
      project.write("parts/two.cr", "TWO = 2\n")
      project.write("main.cr", %(require "./parts/*"\n) + MAIN.sub(%("Hello \#{name}"), %("Hi \#{name}")) + "puts ONE\n")
      report = expect_build(project, "Hi world\n11\n0\n1\n", reused: false)
      report["reason"].as_s.should contain("finds other files")
    end
  end

  it "types the program fresh when a macro's program prints something else" do
    with_project("infer-persist-macro-run") do |project|
      project.write("number.cr", "puts File.read(ARGV[0]).strip\n")
      project.write("number.txt", "7\n")
      run_main = MAIN + "puts {{ run(\"./number\", \"number.txt\") }}\n"
      project.write("main.cr", run_main)
      expect_build(project, "Hello world\n11\n0\n7\n", reused: false)

      project.write("helper.cr", HELPER.sub("    1\n", "    5\n"))
      expect_build(project, "Hello world\n15\n0\n7\n", reused: true)

      project.write("number.txt", "8\n")
      project.write("helper.cr", HELPER)
      report = expect_build(project, "Hello world\n11\n0\n8\n", reused: false)
      report["reason"].as_s.should contain("whose output changed")
    end
  end
end
