require "./spec_helper"
require "./support/inference_report"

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
  def build(extra_env = {} of String => String) : {Process::Result, String?, InferenceReport?}
    File.delete?(report_filename)
    env = {
      "CRYSTAL_CACHE_DIR"          => cache_directory,
      "CRYSTAL_INFER_PERSIST"      => "1",
      "CRYSTAL_INFER_REUSE_VERIFY" => "1",
      "CRYSTAL_INFER_REUSE_REPORT" => report_filename,
    }
    env.merge!(extra_env)
    result = capture_result_within([crystal, "build", "--incremental", "main.cr", "-o", "app"], env: env, chdir: @directory)
    report = InferenceReport.from_json(File.read(report_filename)) if File.exists?(report_filename)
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
  with_tempfile("cold-symbol-#{label}") do |directory|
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
  report ||= fail "missing inference decision"
  report.reused?.should eq(reused)
  if reused
    report.verify_differences.should eq(0_u32)
    (report.snapshot_load_seconds || fail "missing snapshot load duration").should be > 0.0
  end
  report
end

private record SnapshotHeader, format_version : UInt32, compiler_identity : String,
  list_of_arguments : Array(String), working_directory : String, env : Hash(String, String) do
  include JSON::Serializable
end

# Changes only the compiler identity, keeping the snapshot bytes intact.
private def rewrite_header(filename : String) : Nil
  bytes = File.read(filename).to_slice
  magic = 8_u32
  size = IO::ByteFormat::LittleEndian.decode(UInt32, bytes[magic, 4])
  header = SnapshotHeader.from_json(String.new(bytes[magic + 4_u32, size]))
  new_header = header.copy_with(compiler_identity: "another-compiler").to_json
  File.open(filename, "w") do |file|
    file.write(bytes[0, magic])
    file.write_bytes(new_header.bytesize.to_u32, IO::ByteFormat::LittleEndian)
    file.write(new_header.to_slice)
    file.write(bytes[(magic + 4_u32 + size)..])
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
      report.reason.should contain("no snapshot")
      project.list_of_snapshots.size.should eq(1)

      project.write("main.cr", MAIN.sub(%("Hello \#{name}"), %("Hi \#{name}")))
      report = expect_build(project, "Hi world\n11\n0\n", reused: true)
      report.retyped_instances.should eq(1_u32)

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
      report.added_methods.should eq(1_u32)

      project.write("main.cr", added + "class Other\nend\nputs Other.new.is_a?(Other)\n")
      report = expect_build(project, "Hello world\n16\n0\ntrue\n", reused: false)
      report.reason.should contain("outside a method body")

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
      report.reason.should contain("could not be read")

      File.write(snapshot, "not a snapshot at all")
      project.write("main.cr", MAIN)
      report = expect_build(project, "Hello world\n11\n0\n", reused: false)
      report.reason.should contain("not a snapshot file")
    end
  end

  it "types the program fresh for a snapshot from another compiler build" do
    with_project("infer-persist-compiler") do |project|
      expect_build(project, "Hello world\n11\n0\n", reused: false)
      rewrite_header(project.list_of_snapshots.first)
      project.write("main.cr", MAIN.sub(%("Hello \#{name}"), %("Hi \#{name}")))
      report = expect_build(project, "Hi world\n11\n0\n", reused: false)
      report.reason.should contain("another compiler build")
    end
  end

  it "types the program fresh when the compiler environment changes" do
    with_project("infer-persist-env") do |project|
      expect_build(project, "Hello world\n11\n0\n", reused: false)
      project.write("main.cr", MAIN.sub(%("Hello \#{name}"), %("Hi \#{name}")))
      report = expect_build(project, "Hi world\n11\n0\n", reused: false, extra_env: {"CRYSTAL_INFER_PERSIST_SPEC_SETTING" => "1"})
      report.reason.should contain("environment differs")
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
      report.reason.should contain("finds other files")
    end
  end

  it "rebuilds a missing generator with its own compiler after loading the snapshot" do
    with_project("infer-persist-missing-generator") do |project|
      project.write("number.cr", %(puts {{ flag?(:release) ? 7 : 9 }}\n))
      project.write("main.cr", MAIN + %(puts {{ run("./number") }}\n))
      expect_build(project, "Hello world\n11\n0\n7\n", reused: false)
      generators = Dir.glob(File.join(project.cache_directory, "**", "macro_run"))
      generators.size.should eq(1)
      generator = generators.first
      File.delete(generator)
      File.exists?(generator).should be_false

      # The helper is also a sibling of the generator. Replaying the
      # generator must preserve its release flag and the new helper body.
      project.write("helper.cr", HELPER.sub("    1\n", "    5\n"))
      expect_build(project, "Hello world\n15\n0\n7\n", reused: true)
      File.exists?(generator).should be_true
      project.write("helper.cr", HELPER)
      expect_build(project, "Hello world\n11\n0\n7\n", reused: true)
    end
  end

  it "rechecks the original generator query before replaying a retained caller" do
    with_project("generator-selection-persist") do |project|
      Dir.mkdir_p(File.join(project.directory, "tools/number"))
      project.write("tools/number/number.cr", "puts 7\n")
      project.write("main.cr", MAIN + %(puts {{ run("./tools/number") }}\n))
      expect_build(project, "Hello world\n11\n0\n7\n", reused: false)
      project.write("tools/number.cr", "puts 8\n")
      project.write("helper.cr", HELPER.sub("    1\n", "    5\n"))
      expect_build(project, "Hello world\n15\n0\n8\n", reused: false)
      File.delete(File.join(project.directory, "tools/number.cr"))
      project.write("helper.cr", HELPER)
      expect_build(project, "Hello world\n11\n0\n7\n", reused: false)
    end
  end

  it "rechecks a newly preferred dependency before keeping generator output" do
    with_project("preferred-persist") do |project|
      Dir.mkdir_p(File.join(project.directory, "tools"))
      Dir.mkdir_p(File.join(project.directory, "support/prefix"))
      project.write("tools/number.cr", %(require "../support/prefix"\nputs PREFIX\n))
      project.write("support/prefix/prefix.cr", "PREFIX = 7\n")
      project.write("main.cr", MAIN + %(puts {{ run("./tools/number") }}\n))
      expect_build(project, "Hello world\n11\n0\n7\n", reused: false)
      project.write("support/prefix.cr", "PREFIX = 8\n")
      project.write("helper.cr", HELPER.sub("    1\n", "    5\n"))
      expect_build(project, "Hello world\n15\n0\n8\n", reused: false)
      File.delete(File.join(project.directory, "support/prefix.cr"))
      project.write("helper.cr", HELPER)
      expect_build(project, "Hello world\n11\n0\n7\n", reused: false)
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
      report.reason.should contain("whose output changed")
    end
  end

  it "builds again when only a file a macro read changes after a build that reused the snapshot" do
    with_project("infer-persist-read-file") do |project|
      project.write("message.txt", "first\n")
      project.write("main.cr", MAIN + %(puts {{ read_file("message.txt").strip }}\n))
      expect_build(project, "Hello world\n11\n0\nfirst\n", reused: false)

      project.write("helper.cr", HELPER.sub("    1\n", "    5\n"))
      expect_build(project, "Hello world\n15\n0\nfirst\n", reused: true)

      # The build that reused the snapshot ran no macro, and its cache still
      # records what the macros read.
      path = File.join(project.directory, "message.txt")
      timestamp = File.info(path).modification_time
      project.write("message.txt", "FIRST\n")
      File.utime(timestamp, timestamp, path)
      File.info(path).modification_time.should eq(timestamp)
      report = expect_build(project, "Hello world\n15\n0\nFIRST\n", reused: false)
      report.reason.should contain("message.txt")
    end
  end

  it "preserves missing optional reads and existence checks across snapshot reuse" do
    with_project("infer-persist-optional") do |project|
      project.write("main.cr", MAIN + <<-CRYSTAL)
        puts {{ read_file?("optional.txt") || "absent" }}
        puts {{ file_exists?("flag.txt") }}
        CRYSTAL
      expect_build(project, "Hello world\n11\n0\nabsent\nfalse\n", reused: false)
      project.write("helper.cr", HELPER.sub("    1\n", "    5\n"))
      expect_build(project, "Hello world\n15\n0\nabsent\nfalse\n", reused: true)
      project.write("optional.txt", "")
      expect_build(project, "Hello world\n15\n0\n\nfalse\n", reused: false)

      project.write("helper.cr", HELPER)
      expect_build(project, "Hello world\n11\n0\n\nfalse\n", reused: true)
      project.write("flag.txt", "")
      expect_build(project, "Hello world\n11\n0\n\ntrue\n", reused: false)
    end
  end
end

describe InferenceReport do
  it "decodes zero and the largest representable count for every observation" do
    zero = InferenceReport.from_json(%({"reused":true,"reason":"hit","server_pid":0,"retyped_instances":0,"added_methods":0,"removed_methods":0,"replayed_expansions":0,"program_runs":0,"verify_differences":0,"snapshot_load_seconds":0.0}))
    zero.server_pid.should eq(0_u32)
    zero.retyped_instances.should eq(0_u32)
    zero.added_methods.should eq(0_u32)
    zero.removed_methods.should eq(0_u32)
    zero.replayed_expansions.should eq(0_u32)
    zero.program_runs.should eq(0_u32)
    zero.verify_differences.should eq(0_u32)
    zero.snapshot_load_seconds.should eq(0.0)

    full = InferenceReport.from_json(%({"reused":false,"reason":"miss","server_pid":4294967295,"retyped_instances":4294967295,"added_methods":4294967295,"removed_methods":4294967295,"replayed_expansions":4294967295,"program_runs":4294967295,"verify_differences":4294967295,"snapshot_load_seconds":1.7976931348623157e308}))
    full.server_pid.should eq(UInt32::MAX)
    full.retyped_instances.should eq(UInt32::MAX)
    full.added_methods.should eq(UInt32::MAX)
    full.removed_methods.should eq(UInt32::MAX)
    full.replayed_expansions.should eq(UInt32::MAX)
    full.program_runs.should eq(UInt32::MAX)
    full.verify_differences.should eq(UInt32::MAX)
    full.snapshot_load_seconds.should eq(Float64::MAX)
  end

  it "distinguishes absent optional evidence from an observed zero" do
    report = InferenceReport.from_json(%({"reused":false,"reason":"no snapshot","server_pid":1}))
    report.reused?.should be_false
    report.reason.should eq("no snapshot")
    report.retyped_instances.should be_nil
    report.added_methods.should be_nil
    report.removed_methods.should be_nil
    report.replayed_expansions.should be_nil
    report.program_runs.should be_nil
    report.verify_differences.should be_nil
    report.snapshot_load_seconds.should be_nil
  end

  it "rejects every missing required field and each out-of-range count independently" do
    sample = %({"reused":true,"reason":"hit","server_pid":1,"retyped_instances":1,"added_methods":1,"removed_methods":1,"replayed_expansions":1,"program_runs":1,"verify_differences":1})
    %w[reused reason server_pid].each do |key|
      expect_raises(JSON::SerializableError, "Missing JSON attribute: #{key}") do
        InferenceReport.from_json(sample.sub(%("#{key}":), %("absent_#{key}":)))
      end
    end
    %w[server_pid retyped_instances added_methods removed_methods replayed_expansions program_runs verify_differences].each do |key|
      {"-1", "4294967296"}.each do |value|
        message = key == "server_pid" ? "Can't read UInt32" : "Couldn't parse (UInt32 | Nil) from #{value}"
        expect_raises(JSON::SerializableError, message) do
          InferenceReport.from_json(sample.sub(%("#{key}":1), %("#{key}":#{value})))
        end
      end
    end
  end
end

describe "macro replay evidence persist" do
  it "requires both outputs and preserves direct observations across replay" do
    with_project("repeat-evidence-persist") do |project|
      Dir.mkdir_p(File.join(project.directory, "tools"))
      Dir.mkdir_p(File.join(project.directory, "data"))
      project.write("tools/value.cr", "puts File.read(ARGV[0]).strip\n")
      project.write("data/one", "7\n")
      project.write("data/two", "8\n")
      project.write("message", "A")
      project.write("main.cr", MAIN + <<-CRYSTAL
        puts {{ read_file("message") }}
        puts {{ run("./tools/value", "data/one") }}
        puts {{ run("./tools/value", "data/two") }}
        CRYSTAL
      )
      expect_build(project, "Hello world\n11\n0\nA\n7\n8\n", reused: false)
      project.write("data/one", "7 \n")
      project.write("helper.cr", HELPER.sub("    1\n", "    5\n"))
      same = expect_build(project, "Hello world\n15\n0\nA\n7\n8\n", reused: true)
      same.program_runs.should eq(2_u32)
      project.write("helper.cr", HELPER)
      kept = expect_build(project, "Hello world\n11\n0\nA\n7\n8\n", reused: true)
      kept.program_runs.should eq(0_u32)
      project.write("data/two", "9\n")
      changed = expect_build(project, "Hello world\n11\n0\nA\n7\n9\n", reused: false)
      changed.program_runs.should eq(2_u32)
      changed.reason.should contain("whose output changed")
      project.write("data/one", "7\n")
      project.write("message", "B")
      direct = expect_build(project, "Hello world\n11\n0\nB\n7\n9\n", reused: false)
      direct.reason.should contain("message")
    end
  end
end

describe "#load" do
  it "loads matching snapshot bytes" do
    with_project("snapshot_inputs") do |project|
      expect_build(project, "Hello world\n11\n0\n", reused: false)
      snapshot = project.list_of_snapshots.first
      project.write("helper.cr", HELPER.sub("    1\n", "    5\n"))
      File.file?("#{snapshot}.digest").should be_true
      expect_build(project, "Hello world\n15\n0\n", reused: true)
    end
  end
  context "at the boundary of an intact digest" do
    it "checks the snapshot before adopting it" do
      with_project("snapshot_inputs") do |project|
        expect_build(project, "Hello world\n11\n0\n", reused: false)
        snapshot = project.list_of_snapshots.first
        project.write("helper.cr", HELPER.sub("    1\n", "    5\n"))
        File.read("#{snapshot}.digest").should_not be_empty
        expect_build(project, "Hello world\n15\n0\n", reused: true)
      end
    end
  end
  context "just past the boundary of a missing digest" do
    it "checks the snapshot before adopting it" do
      with_project("snapshot_inputs") do |project|
        expect_build(project, "Hello world\n11\n0\n", reused: false)
        snapshot = project.list_of_snapshots.first
        project.write("helper.cr", HELPER.sub("    1\n", "    5\n"))
        File.delete("#{snapshot}.digest")
        report = expect_build(project, "Hello world\n15\n0\n", reused: false)
        report.reason.should contain("could not be read")
        report.reused?.should be_false
      end
    end
  end
end

describe "#finish" do
  it "replaces the previous digest after retyping" do
    with_project("snapshot_inputs") do |project|
      expect_build(project, "Hello world\n11\n0\n", reused: false)
      snapshot = project.list_of_snapshots.first
      project.write("helper.cr", HELPER.sub("    1\n", "    5\n"))
      earlier = File.read("#{snapshot}.digest")
      expect_build(project, "Hello world\n15\n0\n", reused: true)
      File.read("#{snapshot}.digest").should_not eq(earlier)
    end
  end
  context "at the boundary after restoring the helper" do
    it "publishes matching snapshot evidence" do
      with_project("snapshot_inputs") do |project|
        expect_build(project, "Hello world\n11\n0\n", reused: false)
        snapshot = project.list_of_snapshots.first
        project.write("helper.cr", HELPER.sub("    1\n", "    5\n"))
        File.exists?(snapshot).should be_true
        expect_build(project, "Hello world\n15\n0\n", reused: true)
        project.write("helper.cr", HELPER)
        expect_build(project, "Hello world\n11\n0\n", reused: true)
      end
    end
  end
  context "just past the boundary after changing only the digest" do
    it "publishes matching snapshot evidence" do
      with_project("snapshot_inputs") do |project|
        expect_build(project, "Hello world\n11\n0\n", reused: false)
        snapshot = project.list_of_snapshots.first
        project.write("helper.cr", HELPER.sub("    1\n", "    5\n"))
        File.write("#{snapshot}.digest", "")
        report = expect_build(project, "Hello world\n15\n0\n", reused: false)
        report.reused?.should be_false
        File.read("#{snapshot}.digest").should_not be_empty
      end
    end
  end
end

describe "snapshot header length" do
  it "accepts a header ending at EOF and rejects one extra byte before graph adoption" do
    with_project("header-length") do |project|
      expect_build(project, "Hello world\n11\n0\n", reused: false)
      snapshot = project.list_of_snapshots.first
      {0_u32, 1_u32}.each do |extra|
        bytes = File.read(snapshot).to_slice
        size = IO::ByteFormat::LittleEndian.decode(UInt32, bytes[8, 4])
        File.open(snapshot, "w") do |file|
          file.write(bytes[0, 8])
          file.write_bytes(size + extra, IO::ByteFormat::LittleEndian)
          file.write(bytes[12, size])
        end
        if extra == 0
          project.write("helper.cr", HELPER.sub("    1\n", "    5\n"))
          report = expect_build(project, "Hello world\n15\n0\n", reused: false)
          report.reason.should contain("digest mismatch")
          report.snapshot_load_seconds.should be_nil
        else
          project.write("helper.cr", HELPER)
          report = expect_build(project, "Hello world\n11\n0\n", reused: false)
          report.reason.should contain("invalid header size")
          report.snapshot_load_seconds.should be_nil
        end
      end
    end
  end
end
