require "./spec_helper"
require "./support/method_list_hook"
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
  report["reused"].as_bool.should eq(reused)
  if reused
    report["verify_differences"].as_i.should eq(0)
    report["snapshot_load_seconds"].as_f.should be > 0
  end
  report
end

# A method-list refusal must happen after the previous snapshot loaded.
private record LoadedMethodListing, snapshot_load_seconds : Float64, reused : Bool, reason : String do
  include JSON::Serializable
end

private def expect_loaded_listing(project : InferPersistProject, reused : Bool) : String
  decision = LoadedMethodListing.from_json(File.read(project.report_filename))
  decision.snapshot_load_seconds.should be > 0.0
  decision.reused.should eq(reused)
  decision.reason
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

  MethodListHook::LIST_OF_TRIGGERS.each do |hook, owner, trigger|
    it "checks the method list at a saved #{hook} hook trigger" do
      with_project("infer-persist-hook-#{hook}") do |project|
        source = MethodListHook.source(hook, owner, trigger)
        one = source.sub("class Base\n", "class Base\n  def other; 1; end\n")
        project.write("main.cr", one)
        expect_build(project, "1\n11\n", reused: false)
        project.list_of_snapshots.size.should eq(1_u8)
        project.write("main.cr", one.sub("  def other", "  def spare; 2; end\n  def other"))
        expect_build(project, "2\n11\n", reused: false)
        project.list_of_snapshots.size.should eq(1_u8)

        # With the output still in place the disk cache answers before
        # inference. Removing only that output exercises the saved program.
        result, printed, _ = project.build
        result.should be_success
        printed.should eq("2\n11\n")
        File.exists?(project.report_filename).should be_false
        File.delete(File.join(project.directory, "app"))
        expect_build(project, "2\n11\n", reused: true)

        project.write("main.cr", one)
        expect_build(project, "1\n11\n", reused: false)
      end
    end
  end

  {
    {"first", MethodListHook.first_definition_sources(is_emitted: false)},
    {"last", MethodListHook.last_definition_sources},
    {"emitted", MethodListHook.first_definition_sources(is_emitted: true)},
  }.each do |endpoint, sources|
    it "rechecks the saved #{endpoint} definition when two overloads survive a removal" do
      with_project("s-overloads-#{endpoint}") do |project|
        original, changed, before, after = sources
        settings = {"CRYSTAL_INFER_REUSE_VERIFY" => "0"}
        project.write("main.cr", original)
        expect_build(project, before, reused: false, extra_env: settings)
        project.write("main.cr", changed)
        expect_build(project, after, reused: false, extra_env: settings)
        expect_loaded_listing(project, reused: false).should contain("cannot prove the declaration order of methods for Base")
        project.write("main.cr", original)
        expect_build(project, before, reused: false, extra_env: settings)
        expect_loaded_listing(project, reused: false)
      end
    end
  end

  MethodListHook::LIST_OF_BODY_ERRORS.each do |label, original, edited, message|
    it "checks the #{label} macro diagnostic after a body edit on reload" do
      with_project("saved-observed-#{label}") do |project|
        project.write("main.cr", original)
        expect_build(project, "ok\n", reused: false, extra_env: {"CRYSTAL_INFER_REUSE_VERIFY" => "0"})
        project.write("main.cr", edited)
        failed, printed, _ = project.build({"CRYSTAL_INFER_REUSE_VERIFY" => "0"})
        cold, cold_output = cold_symbol_build(project, label)
        cold.status.exit_code.should eq(1_u8)
        cold.error.should contain("Error: #{message}")
        cold_output.should be_nil
        failed.status.exit_code.should eq(1_u8)
        failed.error.should eq(cold.error)
        printed.should be_nil
        Process.capture(File.join(project.directory, "app")).should eq("ok\n")

        project.write("main.cr", original)
        expect_build(project, "ok\n", reused: true)
        expect_loaded_listing(project, reused: true)
      end
    end
  end

  MethodListHook::LIST_OF_HELPER_CASES.each do |row|
    next unless row[3] == "saved"

    it "#{row[1]} (#{row[2]} helper, saved)" do
      with_project("saved-reader-#{row[2]}") do |project|
        warm = row[2] == "warm"
        MethodListHook.prepare_helper(project.directory, warm)
        source = MethodListHook::HELPER_READER
        project.write("main.cr", source)
        settings = {"CRYSTAL_OPTS" => "--stats"}
        result, printed, _ = project.build(settings)
        MethodListHook.check_helper_cache(result, warm)
        printed.should eq("3\n7\n4\n1\n")
        project.list_of_snapshots.size.should eq(1_u8)

        project.write("helper.cr", HELPER.sub("    1\n", "    5\n"))
        expect_build(project, "3\n7\n4\n5\n", reused: true, extra_env: settings)
        project.write("main.cr", source.sub("    4\n", "    8\n"))
        expect_build(project, "3\n7\n8\n5\n", reused: false, extra_env: settings)
        expect_loaded_listing(project, reused: false).should contain("a macro read the body of method 'right'")
        project.write("main.cr", source)
        expect_build(project, "3\n7\n4\n5\n", reused: false, extra_env: settings)
        expect_loaded_listing(project, reused: false).should contain("a macro read the body of method 'right'")
      end
    end
  end

  MethodListHook::LIST_OF_HEADER_EDITS.each do |label, original, before, after, reused|
    it "tracks the saved #{label} header on edit, repeat and undo" do
      with_project("saved-#{label}") do |project|
        project.write("main.cr", original)
        expect_build(project, before, reused: false)
        project.write("main.cr", original.sub("1_u8", "2_u8"))
        expect_build(project, after, reused: reused)
        reason = expect_loaded_listing(project, reused: reused)
        reason.should eq("method 'a' runs a method_added hook") unless reused
        File.delete(File.join(project.directory, "app"))
        expect_build(project, after, reused: true)
        project.write("main.cr", original)
        expect_build(project, before, reused: reused)
        expect_loaded_listing(project, reused: reused)
      end
    end
  end

  (MethodListHook::LIST_OF_DECLARATION_EDITS + MethodListHook::LIST_OF_MACRO_EDITS).each do |label, original, edited, before, after|
    it "checks the saved #{label} dependency on edit, repeat and undo" do
      with_project("disk-#{label}") do |project|
        settings = {"CRYSTAL_INFER_REUSE_VERIFY" => "0"}
        project.write("main.cr", original)
        expect_build(project, before, reused: false, extra_env: settings)
        project.write("main.cr", edited)
        expect_build(project, after, reused: false, extra_env: settings)
        expect_loaded_listing(project, reused: false)
        File.delete(File.join(project.directory, "app"))
        expect_build(project, after, reused: true)
        expect_loaded_listing(project, reused: true)
        project.write("main.cr", original)
        expect_build(project, before, reused: false, extra_env: settings)
        expect_loaded_listing(project, reused: false)
      end
    end
  end

  it "observes a user method before a generated initializer after reload" do
    with_project("saved-generated-initialize") do |project|
      settings = {"CRYSTAL_INFER_REUSE_VERIFY" => "0"}
      project.write("main.cr", MethodListHook::EMPTY_STRUCT)
      expect_build(project, "initialize\n", reused: false, extra_env: settings)
      project.write("main.cr", MethodListHook::STRUCT_WITH_METHOD)
      expect_build(project, "a\n", reused: false, extra_env: settings)
      expect_loaded_listing(project, reused: false).should contain("cannot prove the declaration order of methods for Base")
      project.write("main.cr", MethodListHook::EMPTY_STRUCT)
      expect_build(project, "initialize\n", reused: false, extra_env: settings)
      expect_loaded_listing(project, reused: false).should contain("cannot prove the declaration order of methods for Base")
    end
  end

  it "checks a first method-list observation after reloading an earlier insertion" do
    with_project("saved-later") do |project|
      original, added, observed = MethodListHook.later_sources
      project.write("main.cr", original)
      expect_build(project, "initial\n", reused: false)
      project.write("main.cr", added)
      expect_build(project, "initial\n", reused: true)
      project.write("main.cr", observed)
      expect_build(project, "spare\n", reused: false)
      # SemanticVisitor wraps the refusal from the macro in a TypeException.
      expect_loaded_listing(project, reused: false).should eq("re-typing raised Crystal::TypeException: expanding macro")
    end
  end

  it "retains the literal spelling of the last name after loading a snapshot" do
    with_project("literal-last") do |project|
      original, after = MethodListHook.literal_sources(is_first: false)
      project.write("main.cr", original)
      expect_build(project, "phase__temp_7\n11\n", reused: false)
      project.write("main.cr", after)
      expect_build(project, "phase__temp_8\n11\n", reused: false)
      expect_loaded_listing(project, reused: false).should contain("writes other code with the edit")
    end
  end

  MethodListHook::LIST_OF_OBSERVERS.each do |hook, owner, trigger|
    {true, false}.each do |is_first|
      endpoint = is_first ? "first" : "last"
      it "observes the saved #{hook} #{endpoint} name alone on either side" do
        with_project("s-#{hook}-#{endpoint}") do |project|
          original, before, after = MethodListHook.single_sources(hook, owner, trigger, is_first)
          settings = {"CRYSTAL_INFER_REUSE_VERIFY" => is_first ? "0" : "1"}
          project.write("main.cr", original)
          expect_build(project, "other\n11\n", reused: false, extra_env: settings)
          { {before, is_first}, {after, !is_first} }.each do |source, changes_answer|
            expected = changes_answer ? "spare\n11\n" : "other\n11\n"
            { {source, expected}, {original, "other\n11\n"} }.each do |text, output|
              project.write("main.cr", text)
              if is_first
                result, printed, _ = project.build(settings)
                result.should be_success
                printed.should eq(output)
              else
                expect_build(project, output, reused: !changes_answer)
              end
              expect_loaded_listing(project, reused: !changes_answer)
            end
          end
        end
      end
    end

    it "rechecks the saved #{hook} order after removing the first overload" do
      with_project("s-overload-#{hook}") do |project|
        original, removed = MethodListHook.overload_sources(hook, owner, trigger)
        settings = {"CRYSTAL_INFER_REUSE_VERIFY" => "0"}
        project.write("main.cr", original)
        expect_build(project, "a\nb\n11\n", reused: false, extra_env: settings)
        project.write("main.cr", removed)
        expect_build(project, "b\na\n11\n", reused: false, extra_env: settings)
        filename = File.realpath(File.join(project.directory, "main.cr"))
        position = hook == "plain" ? "9:6" : "3:1"
        expected = "a macro that listed methods (#{filename}:#{position}) raised when run again: cannot prove the declaration order of methods for Base"
        expect_loaded_listing(project, reused: false).should eq(expected)
        project.write("main.cr", original)
        expect_build(project, "a\nb\n11\n", reused: false, extra_env: settings)
        expect_loaded_listing(project, reused: false)
      end
    end

    it "preserves the saved #{hook} listing order on both sides of a method" do
      with_project("s-order-#{hook}") do |project|
        original, before, after = MethodListHook.ordered_sources(hook, owner, trigger)
        project.write("main.cr", original)
        expect_build(project, "other\nother\n11\n", reused: false)
        project.list_of_snapshots.size.should eq(1_u8)
        File.delete(File.join(project.directory, "app"))
        expect_build(project, "other\nother\n11\n", reused: true)
        { {before, "spare\nother"}, {after, "other\nspare"} }.each do |source, names|
          project.write("main.cr", source)
          expect_build(project, "#{names}\n11\n", reused: false)
          expect_loaded_listing(project, reused: false)
          project.write("main.cr", original)
          expect_build(project, "other\nother\n11\n", reused: false)
          expect_loaded_listing(project, reused: false)
        end
      end
    end
  end

  {true, false}.each do |is_hook|
    {true, false}.each do |is_staged|
      it "preserves one saved registry entry for a #{is_hook ? "hook" : "plain"} macro in #{is_staged ? "two edits" : "one edit"}" do
        with_project("s-reg-#{is_hook}-#{is_staged}") do |project|
          original, added, exposed = MethodListHook.registration_sources(is_hook)
          settings = {"CRYSTAL_INFER_REUSE_VERIFY" => "0"}
          project.write("main.cr", original)
          expect_build(project, "1000\n", reused: false, extra_env: settings)
          project.list_of_snapshots.size.should eq(1_u8)
          if is_staged
            project.write("main.cr", added)
            expect_build(project, "1000\n", reused: false, extra_env: settings)
            expect_loaded_listing(project, reused: false).should eq("cannot prove a method-list macro is safe to repeat")
          end
          project.write("main.cr", exposed)
          result, printed, _ = project.build(settings)
          result.should be_success
          printed.should eq("1\n")
          reason = expect_loaded_listing(project, reused: is_staged)
          reason.should eq("cannot prove a method-list macro is safe to repeat") unless is_staged
        end
      end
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
