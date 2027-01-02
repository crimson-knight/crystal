require "./spec_helper"
require "./support/method_list_hook"
require "json"
require "file_utils"

# Builds with the build server on (`CRYSTAL_INFER_REUSE=1`) and its
# verification on: every build that reuses the kept typed program also types
# the program from scratch and fails when the two differ.
private class InferReuseProject
  getter directory : String
  getter list_of_server_pids = [] of Int64

  def initialize(@directory : String)
    Dir.mkdir_p(@directory)
  end

  def write(name : String, text : String) : Nil
    File.write(File.join(@directory, name), text)
  end

  def report_filename : String
    File.join(@directory, "report.json")
  end

  # Builds `main.cr` and returns the build result, what the program printed
  # (or `nil` when the build failed) and the build server's report. *verify*
  # controls comparison with a fresh type check.
  def build(list_of_extra_args = [] of String, verify : Bool = true) : {Process::Result, String?, JSON::Any}
    File.delete?(report_filename)
    env = {
      "CRYSTAL_CACHE_DIR"                 => File.join(@directory, "cache"),
      "CRYSTAL_INFER_REUSE"               => "1",
      "CRYSTAL_INFER_REUSE_VERIFY"        => verify ? "1" : nil,
      "CRYSTAL_INFER_REUSE_REPORT"        => report_filename,
      "CRYSTAL_INFER_SERVER_IDLE_SECONDS" => "120",
    }
    result = capture_result_within([crystal, "build", "--incremental", *list_of_extra_args, "main.cr", "-o", "app"], env: env, chdir: @directory)
    report = JSON.parse(File.exists?(report_filename) ? File.read(report_filename) : "{}")
    report["server_pid"]?.try { |pid| @list_of_server_pids << pid.as_i64 }
    printed = result.status.success? ? Process.capture_result(File.join(@directory, "app")).output : nil
    {result, printed, report}
  end

  def stop_servers : Nil
    @list_of_server_pids.uniq.each do |pid|
      Process.signal(Signal::TERM, pid) rescue nil
    end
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

private def with_project(name, &)
  with_tempfile(name) do |directory|
    project = InferReuseProject.new(directory)
    project.write("helper.cr", HELPER)
    project.write("main.cr", MAIN)
    begin
      yield project
    ensure
      project.stop_servers
    end
  end
end

# The server key includes the project directory and its cache. Give each
# edit its own key even while a previous server is still shutting down.
private def with_panel_project(edit : String, & : InferReuseProject -> Nil) : String
  with_project("infer-reuse-panel-#{edit}") do |project|
    yield project
    project.directory
  end
end

# Compile the same path with a new cache and a separate output, so even
# a failing control leaves the server's last successful executable intact.
private def cold_literal_build(project : InferReuseProject) : {Process::Result, String?}
  with_tempfile("infer-reuse-literal-control") do |directory|
    Dir.mkdir_p(directory)
    executable = File.join(directory, "cold")
    env = {"CRYSTAL_CACHE_DIR" => File.join(directory, "cache")}
    result = capture_result_within([crystal, "build", "main.cr", "-o", executable], env: env, chdir: project.directory)
    printed = result.status.exit_code == 0 ? Process.capture(executable) : nil
    {result, printed}
  end
end

private def expect_build(project, expected_output, reused : Bool, list_of_extra_args = [] of String, *, verify : Bool = true)
  result, printed, report = project.build(list_of_extra_args, verify: verify)
  result.should be_success
  printed.should eq(expected_output)
  report["reused"].as_bool.should eq(reused)
  if reused && verify
    report["verify_differences"].as_i.should eq(0)
  end
  report
end

describe "`crystal build --incremental` with the build server (CRYSTAL_INFER_REUSE=1)" do
  it "re-types an edited method body, and a restore, in the kept program" do
    with_project("infer-reuse-body") do |project|
      report = expect_build(project, "Hello world\n11\n0\n", reused: false)
      report["reason"].as_s.should contain("no typed program")

      project.write("main.cr", MAIN.sub(%("Hello \#{name}"), %("Hi \#{name}")))
      report = expect_build(project, "Hi world\n11\n0\n", reused: true)
      report["retyped_instances"].as_i.should eq(1)

      project.write("main.cr", MAIN)
      expect_build(project, "Hello world\n11\n0\n", reused: true)

      # A body in another file.
      project.write("helper.cr", HELPER.sub("    1\n", "    5\n"))
      expect_build(project, "Hello world\n15\n0\n", reused: true)
    end
  end

  it "types the whole program again when a callee's signature changes" do
    with_project("infer-reuse-signature") do |project|
      expect_build(project, "Hello world\n11\n0\n", reused: false)
      project.write("helper.cr", HELPER.sub("def self.value : Int32\n", "def self.value(offset : Int32 = 0) : Int32\n"))
      report = expect_build(project, "Hello world\n11\n0\n", reused: false)
      report["reason"].as_s.should contain("removed method 'value' is still called")
    end
  end

  it "types the whole program again when a method makes a class variable thread local" do
    with_project("infer-reuse-thread-local") do |project|
      marked = <<-CRYSTAL
        class Example
          @@flag = 0

          macro mark_flag(value)
            @[ThreadLocal]
            @@flag = {{value}}
          end

          macro share_flag(value)
            @@flag = {{value}}
          end

          macro misplace_flag(value)
            @[ThreadLocal]
            sink(@@flag)
          end

          def self.sink(value : Int32) : Int32
            value
          end

          def self.mark(value : Int32) : Int32
            mark_flag(value)
          end

          def self.flag : Int32
            @@flag
          end
        end

        Example.mark(123)
        Thread.new { Example.mark(456) }.join
        puts Example.flag

        CRYSTAL
      shared = marked.sub("    mark_flag(value)", "    share_flag(value)")
      misplaced = marked.sub("    mark_flag(value)", "    misplace_flag(value)")

      project.write("main.cr", shared)
      expect_build(project, "456\n", reused: false)
      project.write("main.cr", marked)
      report = expect_build(project, "123\n", reused: false)
      report["reason"].as_s.should contain("a method makes a class variable thread local")

      project.write("main.cr", misplaced)
      list_of_errors = Array.new(2) do
        result, _, _ = project.build
        result.should be_failure
        result.error
      end
      list_of_errors.first.should contain("@[ThreadLocal] must precede a statement that writes a class variable, outside of any block or proc in it: put it directly on the class variable write")
      list_of_errors.last.should eq(list_of_errors.first)

      # The server still keeps the program of this same text.
      project.write("main.cr", marked)
      expect_build(project, "123\n", reused: true)
      project.write("main.cr", shared)
      report = expect_build(project, "456\n", reused: false)
      report["reason"].as_s.should contain("a method makes a class variable thread local")
    end
  end

  it "types the whole program again when an instance variable's type changes" do
    with_project("infer-reuse-ivar") do |project|
      expect_build(project, "Hello world\n11\n0\n", reused: false)

      # A body that assigns an instance variable is not re-typed alone.
      project.write("main.cr", MAIN.sub("    @count\n", "    @count = 7\n"))
      report = expect_build(project, "Hello world\n11\n7\n", reused: false)
      report["reason"].as_s.should contain("assigns instance variable @count")

      project.write("main.cr", MAIN.sub("@count : Int32 = 0", "@count : Int32 | String = 0").sub("def count : Int32", "def count : Int32 | String"))
      report = expect_build(project, "Hello world\n11\n0\n", reused: false)
      report["reason"].as_s.should contain("outside a method body")
    end
  end

  it "re-types a body that keeps the same instance variable assignments" do
    with_project("infer-reuse-ivar-kept") do |project|
      main = MAIN.sub("  def total : Int32\n", "  def reset(name : String) : String\n    @count = 0\n    \"reset \#{name}\"\n  end\n\n  def total : Int32\n") + "puts counter.reset(\"a\")\n"
      project.write("main.cr", main)
      expect_build(project, "Hello world\n11\n0\nreset a\n", reused: false)

      # Another line of the body changes; the assignment stays as it was.
      project.write("main.cr", main.sub(%("reset \#{name}"), %("cleared \#{name}")))
      report = expect_build(project, "Hello world\n11\n0\ncleared a\n", reused: true)
      report["retyped_instances"].as_i.should eq(1)

      # The assigned value changes: the type guess could change, so it types fresh.
      project.write("main.cr", main.sub("    @count = 0\n", "    @count = 1\n"))
      report = expect_build(project, "Hello world\n11\n0\nreset a\n", reused: false)
      report["reason"].as_s.should contain("assigns instance variable @count")
    end
  end

  it "types the whole program again for a new overload called from outside a method" do
    with_project("infer-reuse-overload") do |project|
      expect_build(project, "Hello world\n11\n0\n", reused: false)
      project.write("main.cr", MAIN.sub("  def total : Int32\n", "  def greet(name : Int32) : String\n    \"Number \#{name}\"\n  end\n\n  def total : Int32\n")
        .sub(%(puts counter.count\n), %(puts counter.count\nputs counter.greet(3)\n)))
      report = expect_build(project, "Hello world\n11\n0\nNumber 3\n", reused: false)
      report["reason"].as_s.should contain("outside a method body")
    end
  end

  it "verifies removal of an original method down to an empty class and back" do
    with_project("infer-reuse-original-remove") do |project|
      two = <<-CRYSTAL
        class Runner
          def configure : Int32
            3
          end

          def other : Int32
            1
          end
        end

        puts 11
        CRYSTAL
      one = two.sub("  def configure : Int32\n    3\n  end\n\n", "")
      empty = one.sub("  def other : Int32\n    1\n  end\n", "")
      project.write("main.cr", two)
      expect_build(project, "11\n", reused: false)
      {one, empty, one, two}.each do |source|
        project.write("main.cr", source)
        expect_build(project, "11\n", reused: true)
      end
    end
  end

  it "verifies addition to an original single-method class" do
    with_project("infer-reuse-original-add") do |project|
      main = "class Runner\n  def original; end\nend\nputs 11\n"
      project.write("main.cr", main)
      expect_build(project, "11\n", reused: false)
      project.write("main.cr", main.sub("  def original", "  def spare; end\n  def original"))
      expect_build(project, "11\n", reused: true)
    end
  end

  it "rechecks the code emitted by a removed original method's hook" do
    with_project("infer-reuse-original-hook") do |project|
      main = <<-CRYSTAL
        class Runner
          macro method_added(definition)
            puts 7
          end
          def configure; end
          def other; end
        end
        puts 11
        CRYSTAL
      project.write("main.cr", main)
      expect_build(project, "7\n7\n11\n", reused: false)
      project.write("main.cr", main.sub("  def configure; end\n", ""))
      expect_build(project, "7\n11\n", reused: false)
      expect_build(project, "7\n11\n", reused: true)
    end
  end

  MethodListHook::LIST_OF_TRIGGERS.each do |hook, owner, trigger|
    it "observes the method list at the #{hook} hook trigger" do
      with_project("infer-reuse-hook-#{hook}") do |project|
        empty = MethodListHook.source(hook, owner, trigger)
        one = empty.sub("class Base\n", "class Base\n  def other; 1; end\n")
        two = one.sub("  def other", "  def spare; 2; end\n  def other")
        three = two.sub("  def spare", "  def third; 3; end\n  def spare")
        project.write("main.cr", empty)
        expect_build(project, "0\n11\n", reused: false)
        project.write("main.cr", one)
        expect_build(project, "1\n11\n", reused: false)
        project.write("main.cr", two)
        expect_build(project, "2\n11\n", reused: false)
        expect_build(project, "2\n11\n", reused: true)
        project.write("main.cr", three)
        expect_build(project, "3\n11\n", reused: false)
        project.write("main.cr", two)
        expect_build(project, "2\n11\n", reused: false)
        project.write("main.cr", one)
        expect_build(project, "1\n11\n", reused: false)
        project.write("main.cr", empty)
        expect_build(project, "0\n11\n", reused: false)
      end
    end

    it "observes new methods inside a proc at the #{hook} hook trigger" do
      with_project("infer-reuse-proc-#{hook}") do |project|
        source = MethodListHook.source(hook, owner, trigger, "->{ {{ Base.methods.size }} }.call")
        one = source.sub("class Base\n\nend", "class Base\n  def other; 1; end\nend")
        project.write("main.cr", one)
        expect_build(project, "1\n11\n", reused: false)
        project.write("main.cr", one.sub("  def other", "  def spare; 2; end\n  def other"))
        expect_build(project, "2\n11\n", reused: false)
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
    it "rechecks the #{endpoint} definition when two overloads survive a removal" do
      with_project("overloads-#{endpoint}") do |project|
        original, changed, before, after = sources
        project.write("main.cr", original)
        expect_build(project, before, reused: false, verify: false)
        project.write("main.cr", changed)
        expect_build(project, after, reused: false, verify: false)
        project.write("main.cr", original)
        expect_build(project, before, reused: false, verify: false)
      end
    end
  end

  MethodListHook::LIST_OF_BODY_ERRORS.each do |label, original, edited, message|
    it "checks the #{label} macro diagnostic after a body edit" do
      with_project("observed-#{label}") do |project|
        project.write("main.cr", original)
        expect_build(project, "ok\n", reused: false, verify: false)
        project.write("main.cr", edited)
        failed, printed, _ = project.build(verify: false)
        cold, cold_output = cold_literal_build(project)
        cold.status.exit_code.should eq(1_u8)
        cold.error.should contain("Error: #{message}")
        cold_output.should be_nil
        failed.status.exit_code.should eq(1_u8)
        failed.error.should eq(cold.error)
        printed.should be_nil
        Process.capture(File.join(project.directory, "app")).should eq("ok\n")

        project.write("main.cr", original)
        expect_build(project, "ok\n", reused: true)
      end
    end
  end

  MethodListHook::LIST_OF_HELPER_CASES.each do |row|
    next unless row[3] == "live"

    it "#{row[1]} (#{row[2]} helper, live)" do
      with_project("live-reader-#{row[2]}") do |project|
        warm = row[2] == "warm"
        MethodListHook.prepare_helper(project.directory, warm)
        source = MethodListHook::HELPER_READER
        project.write("main.cr", source)
        settings = ["--stats"]
        result, printed, _ = project.build(settings)
        MethodListHook.check_helper_cache(result, warm)
        printed.should eq("3\n7\n4\n1\n")

        project.write("helper.cr", HELPER.sub("    1\n", "    5\n"))
        expect_build(project, "3\n7\n4\n5\n", reused: true, list_of_extra_args: settings)
        project.write("main.cr", source.sub("    4\n", "    8\n"))
        expect_build(project, "3\n7\n8\n5\n", reused: false, list_of_extra_args: settings)
        project.write("main.cr", source)
        expect_build(project, "3\n7\n4\n5\n", reused: false, list_of_extra_args: settings)
      end
    end
  end

  MethodListHook::LIST_OF_HEADER_EDITS.each do |label, original, before, after, reused|
    it "tracks the #{label} header on edit, repeat and undo" do
      with_project("live-#{label}") do |project|
        project.write("main.cr", original)
        expect_build(project, before, reused: false, verify: false)
        project.write("main.cr", original.sub("1_u8", "2_u8"))
        report = expect_build(project, after, reused: reused)
        report["reason"].as_s.should eq("method 'a' runs a method_added hook") unless reused
        expect_build(project, after, reused: true)
        project.write("main.cr", original)
        expect_build(project, before, reused: reused)
      end
    end
  end

  (MethodListHook::LIST_OF_DECLARATION_EDITS + MethodListHook::LIST_OF_MACRO_EDITS).each do |label, original, edited, before, after|
    it "checks the #{label} dependency on edit, repeat and undo" do
      with_project("origin-#{label}") do |project|
        project.write("main.cr", original)
        expect_build(project, before, reused: false, verify: false)
        project.write("main.cr", edited)
        expect_build(project, after, reused: false, verify: false)
        File.delete(File.join(project.directory, "app"))
        expect_build(project, after, reused: true, verify: false)
        project.write("main.cr", original)
        expect_build(project, before, reused: false, verify: false)
      end
    end
  end

  it "observes a user method before a generated initializer" do
    with_project("generated-initialize") do |project|
      project.write("main.cr", MethodListHook::EMPTY_STRUCT)
      expect_build(project, "initialize\n", reused: false, verify: false)
      project.write("main.cr", MethodListHook::STRUCT_WITH_METHOD)
      expect_build(project, "a\n", reused: false, verify: false)
      project.write("main.cr", MethodListHook::EMPTY_STRUCT)
      expect_build(project, "initialize\n", reused: false, verify: false)
    end
  end

  it "retains the literal spelling of the first name on insertion and removal" do
    with_project("literal-first") do |project|
      original, before = MethodListHook.literal_sources(is_first: true)
      project.write("main.cr", original)
      expect_build(project, "phase__temp_7\n11\n", reused: false, verify: false)
      project.write("main.cr", before)
      expect_build(project, "phase__temp_8\n11\n", reused: false, verify: false)
      project.write("main.cr", original)
      expect_build(project, "phase__temp_7\n11\n", reused: false, verify: false)
    end
  end

  MethodListHook::LIST_OF_OBSERVERS.each do |hook, owner, trigger|
    {true, false}.each do |is_first|
      endpoint = is_first ? "first" : "last"
      it "observes the #{hook} #{endpoint} name alone on either side" do
        with_project("#{hook}-#{endpoint}") do |project|
          original, before, after = MethodListHook.single_sources(hook, owner, trigger, is_first)
          project.write("main.cr", original)
          expect_build(project, "other\n11\n", reused: false, verify: !is_first)
          { {before, is_first}, {after, !is_first} }.each do |source, changes_answer|
            project.write("main.cr", source)
            expected = changes_answer ? "spare\n11\n" : "other\n11\n"
            expect_build(project, expected, reused: !changes_answer, verify: !is_first)
            project.write("main.cr", original)
            expect_build(project, "other\n11\n", reused: !changes_answer, verify: !is_first)
          end
        end
      end
    end

    it "rechecks the #{hook} order after removing the first overload" do
      with_project("overload-#{hook}") do |project|
        original, removed = MethodListHook.overload_sources(hook, owner, trigger)
        project.write("main.cr", original)
        expect_build(project, "a\nb\n11\n", reused: false, verify: false)
        project.write("main.cr", removed)
        expect_build(project, "b\na\n11\n", reused: false, verify: false)
        project.write("main.cr", original)
        expect_build(project, "a\nb\n11\n", reused: false, verify: false)
      end
    end

    it "preserves the #{hook} listing order without verification" do
      with_project("order-#{hook}") do |project|
        original, before, after = MethodListHook.ordered_sources(hook, owner, trigger)
        project.write("main.cr", original)
        expect_build(project, "other\nother\n11\n", reused: false, verify: false)
        { {before, "spare\nother"}, {after, "other\nspare"} }.each do |source, names|
          project.write("main.cr", source)
          expect_build(project, "#{names}\n11\n", reused: false, verify: false)
          project.write("main.cr", original)
          expect_build(project, "other\nother\n11\n", reused: false, verify: false)
        end
      end
    end
  end

  {true, false}.each do |is_hook|
    {true, false}.each do |is_staged|
      it "preserves one registry entry for a #{is_hook ? "hook" : "plain"} macro in #{is_staged ? "two edits" : "one edit"}" do
        with_project("register-#{is_hook}-#{is_staged}") do |project|
          original, added, exposed = MethodListHook.registration_sources(is_hook)
          project.write("main.cr", original)
          expect_build(project, "1000\n", reused: false)
          if is_staged
            project.write("main.cr", added)
            expect_build(project, "1000\n", reused: false)
          end
          project.write("main.cr", exposed)
          expect_build(project, "1\n", reused: is_staged)
        end
      end
    end
  end

  it "checks a first method-list observation after an earlier insertion" do
    with_project("later-read") do |project|
      original, added, observed = MethodListHook.later_sources
      project.write("main.cr", original)
      expect_build(project, "initial\n", reused: false)
      project.write("main.cr", added)
      expect_build(project, "initial\n", reused: true)
      project.write("main.cr", observed)
      expect_build(project, "spare\n", reused: false)
    end
  end

  it "reports a deliberate verification disagreement at the root and keeps the old executable" do
    with_project("different-root") do |project|
      # Verification.fresh_digest removes the build-server flag. The two
      # processes therefore expand different literals at the same root.
      source = <<-'CRYSTAL'
        class Runner
          def spare
            7_u8
          end
        end
        puts {{ env("CRYSTAL_INFER_REUSE") ? 1 : 2 }}
        CRYSTAL
      project.write("main.cr", source)
      expect_build(project, "1\n", reused: false)
      project.write("main.cr", source.sub("7_u8", "8_u8"))
      result, printed, _ = project.build
      result.status.exit_code.should eq(1_u8)
      result.error.should contain("Error: infer reuse verification failed: 1 typed defs differ from a fresh type check\n  <root>\n")
      printed.should be_nil
      Process.capture(File.join(project.directory, "app")).should eq("1\n")
    end
  end

  it "keeps an unrelated edit and observes the moved hook trigger" do
    with_project("infer-reuse-hook-moved") do |project|
      source = "class Peer\nend\n" + MethodListHook.source("inherited", "class Watch", "class Kid < Watch\nend")
      one = source.sub("class Base\n", "class Base\n  def other; 1; end\n") + "\nclass Base\nend\n"
      project.write("main.cr", one)
      expect_build(project, "1\n11\n", reused: false)

      later = one.sub("class Base\nend", "class Base\n  def later; 3; end\nend")
      project.write("main.cr", later)
      expect_build(project, "1\n11\n", reused: true)
      moved = later.sub("class Peer\n", "class Peer\n  def peer\n    7\n  end\n")
      project.write("main.cr", moved)
      expect_build(project, "1\n11\n", reused: true)

      project.write("main.cr", moved.sub("  def other", "  def spare; 2; end\n  def other"))
      expect_build(project, "2\n11\n", reused: false)
    end
  end

  it "observes a hook trigger generated by another macro" do
    with_project("infer-reuse-hook-generated") do |project|
      source = "macro declare_kid\n  class Kid < Watch\n  end\nend\n" + MethodListHook.source("inherited", "class Watch", "declare_kid")
      one = source.sub("class Base\n", "class Base\n  def other; 1; end\n") + "\nclass Base\nend\n"
      project.write("main.cr", one)
      expect_build(project, "1\n11\n", reused: false)
      later = one.sub("class Base\nend", "class Base\n  def later; 3_u8; end\nend")
      project.write("main.cr", later)
      expect_build(project, "1\n11\n", reused: true)
      project.write("main.cr", later.sub("  def other", "  def spare; 2; end\n  def other"))
      expect_build(project, "2\n11\n", reused: false)
    end
  end

  it "rechecks a hook trigger after a method is added in a required file" do
    with_project("infer-reuse-hook-required") do |project|
      source = MethodListHook.source("included", "module Watch", "class Kid\n  include Watch\nend")
      project.write("main.cr", source.sub("class Base\n\nend", %(require "./helper")))
      helper = "class Base\n  def other; 1; end\nend\n"
      project.write("helper.cr", helper)
      expect_build(project, "1\n11\n", reused: false)
      project.write("helper.cr", helper.sub("  def other", "  def spare; 2; end\n  def other"))
      expect_build(project, "2\n11\n", reused: false)
    end
  end

  it "keeps the original program when a hook trigger raises on the new list" do
    with_project("infer-reuse-hook-error") do |project|
      source = MethodListHook.source("inherited", "class Watch", "class Kid < Watch\nend")
      checked = source.sub("    puts {{", "    {% if Base.methods.size > 1 %}\n      {% raise \"only one method\" %}\n    {% end %}\n    puts {{")
      one = checked.sub("class Base\n", "class Base\n  def other; 1; end\n")
      project.write("main.cr", one)
      expect_build(project, "1\n11\n", reused: false)
      project.write("main.cr", one.sub("  def other", "  def spare; 2; end\n  def other"))
      result, printed, _ = project.build
      result.status.exit_code.should eq(1)
      result.error.should contain("Error: only one method")
      printed.should be_nil
      Process.capture(File.join(project.directory, "app")).should eq("1\n11\n")

      project.write("main.cr", one)
      expect_build(project, "1\n11\n", reused: true)
    end
  end

  it "keeps call-based and finished hook triggers at their own stages" do
    with_project("infer-reuse-hook-stages") do |project|
      source = <<-CRYSTAL
        class Watch
          macro method_added(method)
            puts {{ Base.methods.size }}
          end
          macro finished
            puts {{ Base.methods.size }}
          end
        end
        class Base
          def other; 1; end
        end
        class Watch
          def trigger; 1; end
        end
        puts 11
        CRYSTAL
      project.write("main.cr", source)
      expect_build(project, "1\n11\n1\n", reused: false)
      project.write("main.cr", source.sub("  def other", "  def spare; 2; end\n  def other"))
      expect_build(project, "2\n11\n2\n", reused: false)
    end
  end

  it "still rejects the removal of a called original method" do
    with_project("infer-reuse-original-call") do |project|
      main = "class Runner\n  def configure; 3; end\nend\nputs Runner.new.configure\n"
      project.write("main.cr", main)
      expect_build(project, "3\n", reused: false)
      project.write("main.cr", main.sub("  def configure; 3; end\n", ""))
      result, printed, _ = project.build
      result.status.exit_code.should eq(1)
      printed.should be_nil
      result.error.should contain("undefined method 'configure' for Runner")

      project.write("main.cr", main)
      expect_build(project, "3\n", reused: true)
    end
  end

  it "re-types a body that grew, with the lines after it moved" do
    with_project("infer-reuse-lines") do |project|
      expect_build(project, "Hello world\n11\n0\n", reused: false)
      grown = MAIN.sub("    Helper.value + 10\n", "    base = Helper.value\n    offset = 10\n    base + offset\n")
      project.write("main.cr", grown)
      report = expect_build(project, "Hello world\n11\n0\n", reused: true)
      report["reason"].as_s.should contain("lines moved")

      # A second move on top of the first, then back to the start.
      project.write("main.cr", grown.sub(%("Hello \#{name}"), %(greeting = "Hello"\n    "\#{greeting} \#{name}")))
      expect_build(project, "Hello world\n11\n0\n", reused: true)
      project.write("main.cr", MAIN)
      expect_build(project, "Hello world\n11\n0\n", reused: true)
    end
  end

  it "types a statement after the end of an added or removed method afresh" do
    with_project("infer-reuse-shared-line") do |project|
      main = "class Runner\n  def other\n    1\n  end\nend\nputs 11\n"
      added = main.sub("  def other", "  def spare : Int32\n    1\n  end; puts 7\n\n  def other")
      project.write("main.cr", main)
      expect_build(project, "11\n", reused: false)

      project.write("main.cr", added)
      expect_build(project, "7\n11\n", reused: false)
      expect_build(project, "7\n11\n", reused: true)

      project.write("main.cr", main)
      expect_build(project, "11\n", reused: false)
      expect_build(project, "11\n", reused: true)
    end
  end

  {
    {"statement", "# one\"; puts 7", "# one\"; puts 8", "a\n# one\n7\n1\n", "a\n# one\n8\n1\n"},
    {"text", "# one\"", "# two\"", "a\n# one\n1\n", "a\n# two\n1\n"},
  }.each do |change, original, edited, before_output, after_output|
    it "matches a clean build for a multiline literal #{change} edit and its reversal" do
      with_project("infer-reuse-literal-#{change}") do |project|
        before = "class Runner\n  puts \"a\n#{original}\n  def spare(x : Int32); 1; end\n  def other; 1; end\nend\nputs Runner.new.other\n"
        after = before.sub(original, edited).sub("Int32", "Int64")
        project.write("main.cr", before)
        expect_build(project, before_output, reused: false)
        { {after, after_output}, {before, before_output} }.each do |source, expected|
          project.write("main.cr", source)
          cold, printed = cold_literal_build(project)
          cold.status.exit_code.should eq(0)
          printed.should eq(expected)
          expect_build(project, printed, reused: false)
        end
      end
    end
  end

  {
    {"text", "# one", "# two", "Int32"},
    {"header", "one", "two", "Int64"},
  }.each do |change, original, edited, argument_type|
    it "matches a clean build after a multiline quoted symbol #{change} edit and its reversal" do
      with_project("infer-reuse-symbol-#{change}") do |project|
        before = "class Runner\n  puts :\"a\n    #{original}\"\n  def spare(x : Int32) : Int32\n    1\n  end\n  def other : Int32\n    1\n  end\nend\nputs Runner.new.other\n"
        after = before.sub(original, edited).sub("x : Int32", "x : #{argument_type}")
        project.write("main.cr", before)
        expect_build(project, "a\n    #{original}\n1\n", reused: false)
        { {after, edited}, {before, original} }.each do |source, text|
          project.write("main.cr", source)
          cold, printed = cold_literal_build(project)
          cold.status.exit_code.should eq(0_u8)
          printed.should eq("a\n    #{text}\n1\n")
          expect_build(project, printed, reused: false)
        end

        project.write("main.cr", before.sub("other : Int32\n    1", "other : Int32\n    2"))
        expect_build(project, "a\n    #{original}\n2\n", reused: true)
      end
    end
  end

  it "reports the line after a multiline quoted symbol and keeps the last program on error" do
    with_project("infer-reuse-symbol-error") do |project|
      source = "puts :\"a\nb\"\nputs __LINE__\n"
      project.write("main.cr", source)
      expect_build(project, "a\nb\n3\n", reused: false)
      project.write("main.cr", source.sub("puts __LINE__", "MissingSymbolType"))
      failed, printed, _ = project.build
      cold, cold_output = cold_literal_build(project)
      cold.status.exit_code.should eq(1_u8)
      cold.error.should contain("In main.cr:3:1")
      cold.error.should contain("Error: undefined constant MissingSymbolType")
      cold_output.should be_nil
      failed.status.exit_code.should eq(1_u8)
      failed.error.should eq(cold.error)
      printed.should be_nil
      Process.capture(File.join(project.directory, "app")).should eq("a\nb\n3\n")

      project.write("main.cr", source)
      expect_build(project, "a\nb\n3\n", reused: true)
    end
  end

  it "keeps the last program when a multiline literal loses its closing quote" do
    with_project("infer-reuse-literal-missing") do |project|
      source = "class Runner\n  puts \"a\n# one\"\n  def spare(x : Int32); 1; end\n  def other; 1; end\nend\nputs Runner.new.other\n"
      project.write("main.cr", source)
      expect_build(project, "a\n# one\n1\n", reused: false)
      project.write("main.cr", source.sub("# one\"", "# one").sub("Int32", "Int64"))
      failed, printed, _ = project.build
      cold, cold_output = cold_literal_build(project)
      cold.status.exit_code.should eq(1)
      cold.error.should contain("Error: Unterminated string literal")
      cold_output.should be_nil
      failed.status.exit_code.should eq(1)
      failed.error.should eq(cold.error)
      printed.should be_nil
      Process.capture(File.join(project.directory, "app")).should eq("a\n# one\n1\n")

      project.write("main.cr", source)
      expect_build(project, "a\n# one\n1\n", reused: true)
    end
  end

  it "adds a method an edited body calls, and removes it again" do
    with_project("infer-reuse-new-method") do |project|
      expect_build(project, "Hello world\n11\n0\n", reused: false)
      added = MAIN.sub("  def total : Int32\n    Helper.value + 10\n", "  def bonus : Int32\n    5\n  end\n\n  def total : Int32\n    Helper.value + 10 + bonus\n")
      project.write("main.cr", added)
      report = expect_build(project, "Hello world\n16\n0\n", reused: true)
      report["added_methods"].as_i.should eq(1)

      # An overload of an existing method whose calls keep their target.
      overload = added.sub("  def bonus : Int32\n", "  def greet(name : Int32) : String\n    \"Number \#{name}\"\n  end\n\n  def bonus : Int32\n")
      project.write("main.cr", overload)
      report = expect_build(project, "Hello world\n16\n0\n", reused: true)
      report["added_methods"].as_i.should eq(1)

      project.write("main.cr", MAIN)
      report = expect_build(project, "Hello world\n11\n0\n", reused: true)
      report["removed_methods"].as_i.should eq(2)
    end
  end

  it "types the whole program again when a new method takes over an existing call" do
    with_project("infer-reuse-takeover") do |project|
      main = MAIN.sub("  def total : Int32\n", "  def describe(value) : String\n    \"any\"\n  end\n\n  def total : Int32\n") + "puts counter.describe(1)\n"
      project.write("main.cr", main)
      expect_build(project, "Hello world\n11\n0\nany\n", reused: false)
      project.write("main.cr", main.sub("  def total : Int32\n", "  def describe(value : Int32) : String\n    \"number\"\n  end\n\n  def total : Int32\n"))
      report = expect_build(project, "Hello world\n11\n0\nnumber\n", reused: false)
      report["reason"].as_s.should contain("matches the call")
    end
  end

  it "types the whole program again for a new method a responds_to? asks about" do
    with_project("infer-reuse-responds-to") do |project|
      main = MAIN + "puts counter.responds_to?(:bonus)\n"
      project.write("main.cr", main)
      expect_build(project, "Hello world\n11\n0\nfalse\n", reused: false)
      project.write("main.cr", main.sub("  def total : Int32\n", "  def bonus : Int32\n    5\n  end\n\n  def total : Int32\n"))
      report = expect_build(project, "Hello world\n11\n0\ntrue\n", reused: false)
      report["reason"].as_s.should contain("responds_to?")
    end
  end

  it "runs again the macros that list methods, and reuses when they write the same code" do
    with_project("infer-reuse-method-list") do |project|
      main = MAIN + "puts {{ Counter.methods.select(&.name.starts_with?(\"to\")).size }}\nputs {{ Counter.methods.size }}\n"
      project.write("main.cr", main)
      expect_build(project, "Hello world\n11\n0\n1\n3\n", reused: false)
      # One listing writes the same code with the new method, the other does not.
      project.write("main.cr", main.sub("  def total : Int32\n", "  def bonus : Int32\n    5\n  end\n\n  def total : Int32\n"))
      report = expect_build(project, "Hello world\n11\n0\n1\n4\n", reused: false)
      report["reason"].as_s.should contain("writes other code with the edit")

      selective = MAIN + "puts {{ Counter.methods.select(&.name.starts_with?(\"to\")).size }}\n"
      project.write("main.cr", selective)
      expect_build(project, "Hello world\n11\n0\n1\n", reused: false)
      project.write("main.cr", selective.sub("  def total : Int32\n", "  def bonus : Int32\n    5\n  end\n\n  def total : Int32\n"))
      report = expect_build(project, "Hello world\n11\n0\n1\n", reused: true)
      report["replayed_expansions"].as_i.should eq(1)
    end
  end

  it "types the whole program again for a new top-level method" do
    with_project("infer-reuse-top-level") do |project|
      expect_build(project, "Hello world\n11\n0\n", reused: false)
      project.write("main.cr", MAIN.sub("class Counter\n", "def bonus : Int32\n  5\nend\n\nclass Counter\n"))
      report = expect_build(project, "Hello world\n11\n0\n", reused: false)
      report["reason"].as_s.should contain("top-level method")
    end
  end

  it "re-types bodies with blocks, and methods of generic types" do
    with_project("infer-reuse-blocks-generics") do |project|
      main = <<-MAIN
        class Crate(T)
          def initialize(@value : T)
          end

          def describe : String
            "crate of \#{@value}"
          end
        end

        class Wrapper(U)
          def initialize(@item : U)
          end

          def item : U
            @item
          end
        end

        class Summer
          def total(list : Array(Int32)) : Int32
            sum = 0
            list.each { |item| sum += item }
            sum
          end

          def twice(& : Int32 -> Int32) : Int32
            yield(1) + yield(2)
          end

          def use_twice : Int32
            twice { |value| value * 10 }
          end
        end

        summer = Summer.new
        puts summer.total([1, 2, 3])
        puts summer.use_twice
        puts Crate.new(1).describe
        puts Crate.new("a").describe

        MAIN
      project.write("main.cr", main)
      expect_build(project, "6\n30\ncrate of 1\ncrate of a\n", reused: false)

      # A block in an edited body, and the block of a call to a method that yields.
      project.write("main.cr", main.sub("sum += item }", "sum += item * 2 }").sub("value * 10 }", "value * 100 }"))
      report = expect_build(project, "12\n300\ncrate of 1\ncrate of a\n", reused: true)
      report["retyped_instances"].as_i.should eq(2)

      # A method of a generic type: one instance per type argument (and the
      # two bodies above, back as they were).
      project.write("main.cr", main.sub(%("crate of \#{@value}"), %("a crate of \#{@value}")))
      report = expect_build(project, "6\n30\na crate of 1\na crate of a\n", reused: true)
      report["retyped_instances"].as_i.should eq(4)

      # One that needs a generic instance the program did not have.
      project.write("main.cr", main.sub(%("crate of \#{@value}"), %("crate of \#{Wrapper.new(@value).item}")))
      report = expect_build(project, "6\n30\ncrate of 1\ncrate of a\n", reused: false)
      report["reason"].as_s.should contain("new generic instances")

      # A method that yields.
      project.write("main.cr", main.sub("yield(1) + yield(2)", "yield(1) + yield(3)"))
      report = expect_build(project, "6\n40\ncrate of 1\ncrate of a\n", reused: false)
      report["reason"].as_s.should contain("takes a block")
    end
  end

  it "types the whole program again when a moved line holds __LINE__" do
    with_project("infer-reuse-line-constant") do |project|
      main = MAIN + "puts __LINE__\n"
      project.write("main.cr", main)
      line = main.lines.size
      expect_build(project, "Hello world\n11\n0\n#{line}\n", reused: false)
      project.write("main.cr", main.sub("    Helper.value + 10\n", "    base = Helper.value\n    base + 10\n"))
      report = expect_build(project, "Hello world\n11\n0\n#{line + 1}\n", reused: false)
      report["reason"].as_s.should contain("__LINE__")
    end
  end

  it "types the whole program again for a reopened class" do
    with_project("infer-reuse-reopen") do |project|
      expect_build(project, "Hello world\n11\n0\n", reused: false)
      # A reopening after the class: its method replaces the original.
      project.write("main.cr", MAIN.sub("counter = Counter.new\n", "class Counter\n  def greet(name : String) : String\n    \"Reopened \#{name}\"\n  end\nend\n\ncounter = Counter.new\n"))
      report = expect_build(project, "Reopened world\n11\n0\n", reused: false)
      report["reason"].as_s.should contain("outside a method body")
    end
  end

  it "types the whole program again when a macro's output changes" do
    with_project("infer-reuse-macro") do |project|
      macro_main = MAIN + "macro make_value(n)\n  def made_value : Int32\n    {{n}}\n  end\nend\n\nmake_value(1)\nputs made_value\n"
      project.write("main.cr", macro_main)
      expect_build(project, "Hello world\n11\n0\n1\n", reused: false)

      # The macro's argument (outside any method body).
      project.write("main.cr", macro_main.sub("make_value(1)", "make_value(2)"))
      report = expect_build(project, "Hello world\n11\n0\n2\n", reused: false)
      report["reason"].as_s.should contain("outside a method body")

      # The macro's own body.
      project.write("main.cr", macro_main.sub("make_value(1)", "make_value(2)").sub("    {{n}}\n", "    {{n}} + 1\n"))
      report = expect_build(project, "Hello world\n11\n0\n3\n", reused: false)
      report["reason"].as_s.should contain("outside a method body")
    end
  end

  it "never reuses a program whose macros read method bodies" do
    with_project("infer-reuse-macro-body") do |project|
      reading_main = MAIN + "puts {{ Counter.methods.map(&.body.stringify).join(\"|\").size }}\n"
      project.write("main.cr", reading_main)
      _, first_output, _ = project.build
      project.write("main.cr", reading_main.sub(%("Hello \#{name}"), %("Hi there \#{name}")))
      result, printed, report = project.build
      result.should be_success
      report["reused"].as_bool.should be_false
      report["reason"].as_s.should contain("read the body")
      printed.should_not eq(first_output)
    end
  end

  it "re-types an edit in a method no macro read, when macros read other methods" do
    with_project("infer-reuse-macro-other") do |project|
      reading_main = MAIN + "puts {{ Counter.methods.map(&.body.stringify).join(\"|\").size }}\n"
      project.write("main.cr", reading_main)
      _, first_output, _ = project.build
      first_output.should_not be_nil

      project.write("helper.cr", HELPER.sub("    1\n", "    5\n"))
      result, printed, report = project.build
      result.should be_success
      report["reused"].as_bool.should be_true
      report["verify_differences"].as_i.should eq(0)
      printed.should eq(first_output.try &.sub("11\n", "15\n"))
    end
  end

  it "runs a macro's program again and types the program fresh when its output changes" do
    with_project("infer-reuse-macro-run") do |project|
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

  it "reselects a nested macro helper when a preferred sibling appears" do
    with_project("infer-reuse-helper-selection") do |project|
      Dir.mkdir_p(File.join(project.directory, "select_number"))
      project.write("select_number/select_number.cr", "puts 7\n")
      project.write("main.cr", MAIN + "puts {{ run(\"./select_number\") }}\n")
      expect_build(project, "Hello world\n11\n0\n7\n", reused: false)
      project.write("select_number.cr", "puts 8\n")
      project.write("helper.cr", HELPER.sub("    1\n", "    5\n"))
      expect_build(project, "Hello world\n15\n0\n8\n", reused: false)
      File.delete(File.join(project.directory, "select_number.cr"))
      project.write("helper.cr", HELPER)
      expect_build(project, "Hello world\n11\n0\n7\n", reused: false)
    end
  end

  it "keeps the macro programs' output when only sources of the program changed" do
    with_project("infer-reuse-macro-run-kept") do |project|
      Dir.mkdir_p(File.join(project.directory, "tools"))
      Dir.mkdir_p(File.join(project.directory, "data"))
      project.write("tools/number.cr", "puts File.read(ARGV[0]).strip\n")
      project.write("data/number.txt", "7\n")
      run_main = MAIN + "puts {{ run(\"./tools/number\", \"data/number.txt\") }}\n"
      project.write("main.cr", run_main)
      expect_build(project, "Hello world\n11\n0\n7\n", reused: false)

      project.write("helper.cr", HELPER.sub("    1\n", "    5\n"))
      report = expect_build(project, "Hello world\n15\n0\n7\n", reused: true)
      (report["program_runs"]?.try(&.as_i?) || 0).should eq(0)
      report["reason"].as_s.should contain("macro program runs kept")

      # A file the program reads changed: the program runs again.
      project.write("data/number.txt", "8\n")
      project.write("helper.cr", HELPER)
      report = expect_build(project, "Hello world\n11\n0\n8\n", reused: false)
      report["reason"].as_s.should contain("whose output changed")
    end
  end

  it "types the whole program again when an edited body changes the method's type" do
    with_project("infer-reuse-return-type") do |project|
      untyped_main = MAIN.sub("def total : Int32", "def total")
      project.write("main.cr", untyped_main)
      expect_build(project, "Hello world\n11\n0\n", reused: false)
      project.write("main.cr", untyped_main.sub("Helper.value + 10", "\"ten\""))
      report = expect_build(project, "Hello world\nten\n0\n", reused: false)
      report["reason"].as_s.should contain("now returns")
    end
  end

  it "reports an error in an edited body and keeps serving" do
    with_project("infer-reuse-error") do |project|
      expect_build(project, "Hello world\n11\n0\n", reused: false)
      project.write("main.cr", MAIN.sub("Helper.value + 10", "Helper.value + \"x\""))
      result, printed, _ = project.build
      result.status.success?.should be_false
      printed.should be_nil
      result.error.should contain("expected argument #1 to 'Int32#+'")

      project.write("main.cr", MAIN.sub("Helper.value + 10", "Helper.value + 20"))
      expect_build(project, "Hello world\n21\n0\n", reused: true)
    end
  end

  it "accepts a @[Bounds] in an edited body nobody calls, and refuses it in one the program calls, as a fresh build does" do
    with_project("infer-reuse-bounds-in-body") do |project|
      with_spare = MAIN.sub("  def total : Int32\n", "  def spare : Int32\n    2\n  end\n\n  def total : Int32\n")
      project.write("main.cr", with_spare)
      expect_build(project, "Hello world\n11\n0\n", reused: false)

      project.write("main.cr", with_spare.sub("    2\n", "    @[Bounds(x: 1..2)]\n    y = 2\n    y\n"))
      expect_build(project, "Hello world\n11\n0\n", reused: true)

      project.write("main.cr", with_spare.sub("    Helper.value + 10\n", "    @[Bounds(x: 1..2)]\n    y = Helper.value + 10\n    y\n"))
      result, printed, report = project.build
      result.status.success?.should be_false
      printed.should be_nil
      result.error.should contain("@[Bounds] applies to methods. Name the parameters on the method annotation")
      report["reused"].as_bool.should be_false
      report["reason"].as_s.should contain("@[Bounds] applies to methods")
    end
  end

  it "types the whole program again when a method is added or removed in a file with a @[Bounds], and only then" do
    with_project("infer-reuse-moved-annotation") do |project|
      total = "  def total : Int32\n"
      bonus = "  def bonus : Int32\n    5\n  end\n\n"
      # Another annotation, also right above the added method, changes nothing.
      ["@[AlwaysInline]", "@[NoInline]"].each_with_index do |other, index|
        annotated = MAIN.sub(total, "  #{other}\n#{total}")
        project.write("main.cr", annotated)
        expect_build(project, "Hello world\n11\n0\n", reused: false)
        project.write("main.cr", index == 0 ? annotated.sub(total, "#{bonus}#{total}") : annotated.sub("  #{other}\n", "#{bonus}  #{other}\n"))
        project.build(verify: false)[2]["reused"].as_bool.should be_true
      end

      greet = "  def greet(name : String) : String\n"
      bounded = MAIN.sub(greet, "  @[Bounds(name: 1..9)]\n#{greet}")
      project.write("main.cr", bounded)
      expect_build(project, "Hello world\n11\n0\n", reused: false)
      # A changed body adds and removes no method.
      project.write("main.cr", bounded.sub("Hello", "Howdy"))
      expect_build(project, "Howdy world\n11\n0\n", reused: true)
      project.write("main.cr", bounded.sub("Hello", "Howdy").sub(total, "#{bonus}#{total}"))
      report = expect_build(project, "Howdy world\n11\n0\n", reused: false)
      report["reason"].as_s.should contain("has a method with @[Bounds], and a method was added or removed there")

      # A method added to another file keeps the program.
      project.write("helper.cr", HELPER.sub("  def self.value", "  def self.spare : Int32\n    2\n  end\n\n  def self.value"))
      project.build(verify: false)[2]["reused"].as_bool.should be_true
    end
  end

  it "refuses, as a fresh build does, when a removed method hid a macro that writes @[Bounds] from a call the program makes" do
    with_project("infer-reuse-hidden-macro") do |project|
      total = "  def total : Int32\n"
      macro_text = "macro limits\n  @[Bounds(x: 1..2)]\n  y = 1\n  y\nend\n\n"
      caller = "  def spare : Int32\n    limits\n  end\n\n"
      hiding = "  def limits : Int32\n    2\n  end\n\n"
      with_hiding = macro_text + MAIN.sub(total, "#{hiding}#{caller}#{total}") + "puts counter.spare\n"
      project.write("main.cr", with_hiding)
      expect_build(project, "Hello world\n11\n0\n2\n", reused: false)

      project.write("main.cr", with_hiding.sub(hiding, ""))
      result, printed, report = project.build
      result.status.success?.should be_false
      printed.should be_nil
      result.error.should contain("@[Bounds] applies to methods")
      report["reused"].as_bool.should be_false
    end
  end

  # An edit can change which method or macro a call reaches in a body that
  # stays as it was. Each answer here is the one a fresh build gives.
  bounds_macro = "macro limits(x)\n  @[Bounds(x: 1..2)]\n  y = 1\nend\n\n"
  holder = "class Holder\n  def limits(x : Int32) : Int32\n    x\n  end\nend\n\n"
  runs_with = "  def configure(&)\n    with Holder.new yield\n  end\n\n"
  runner = "class Runner\n#{runs_with}  def other : Int32\n    1\n  end\nend\n\n"
  caller = "def configure(&)\n  yield\nend\n\ndef spare\n  configure { limits(1) }\nend\n\n"

  it "PL44: answers as a fresh build when a method that runs a block with an object comes, changes and goes" do
    with_project("infer-reuse-block-object") do |project|
      code = "#{bounds_macro}#{holder}#{runner}#{caller}" + MAIN
      # The comparison with a fresh type check fails for any method removed
      # from a first build (#537), so it is off here.
      ["", runs_with, runs_with.sub("with Holder.new yield", "yield"), runs_with, ""].each do |method|
        project.write("main.cr", code.sub(runs_with, method))
        result, printed, _ = project.build(verify: false)
        result.should be_success
        printed.should eq("Hello world\n11\n0\n")
      end
    end
  end

  it "refuses, as a fresh build does, a @[Bounds] that an inserted method takes, and a limit whose constant changed" do
    with_project("infer-reuse-moved-bounds") do |project|
      greet = "  def greet(name : String) : String\n"
      bounded = "LONGEST = 5\n\n#{MAIN.sub(greet, "  @[Bounds(name: 1..LONGEST)]\n#{greet}")}"
      project.write("main.cr", bounded)
      expect_build(project, "Hello world\n11\n0\n", reused: false)
      {
        bounded.sub(greet, "  def bonus(size : Int32) : Int32\n    size\n  end\n\n#{greet}") => "unknown @[Bounds] parameter 'name' on 'bonus'",
        bounded.sub("LONGEST = 5", "LONGEST = 0")                                            => "empty range for 'name'",
      }.each do |text, message|
        project.write("main.cr", text)
        result, printed, report = project.build
        result.status.success?.should be_false
        printed.should be_nil
        result.error.should contain(message)
        report["reused"].as_bool.should be_false
      end
      project.write("main.cr", bounded)
      expect_build(project, "Hello world\n11\n0\n", reused: true)
    end
  end

  # The edits the design panel of #529 named, each compared with a fresh build
  # of the same text: the same exit status, output and error.
  bounded_text = "@[Bounds(x: 1..2)]"
  tree = "alias Tree = Children\nalias Children = Array(Tree)\n\ndef spare(PARAMETER) : Int32\n  BODY\nend\nputs 1\n"
  wire = "require \"json\"\n\nclass Row\n  include JSON::Serializable\n  @[Wire(key: \"z\")]\n  getter x : Int32 = 1\n\n  def initialize\n  end\nend\n\nalias Wire = JSON::Field\nputs Row.new.to_json\n"
  block_files = "macro mark(x)\n  #{bounded_text}\n  y = {{x}}\nend\n\ndef run(&)\n  yield\nend\n"
  method_of_foo = "macro mark(name)\n  #{bounded_text}\n  def marked(x : Int32)\n  end\nend\nmark(1)\n\nclass Foo\n  def mark(name)\n    name + 100\n  end\nend\n\ndef configure(&)\n  with Foo.new yield\nend\n"
  free_variable = "class T\n  macro limits\n    #{bounded_text}\n    y = 1\n  end\nend\n\nclass Row\n  def self.limits\n    7\n  end\nend\n\ndef read(x : T) forall T\n  BODY\nend\n\nputs read(Row.new)\n"
  constant = "macro mark(name)\n  #{bounded_text}\n  def marked(x : Int32)\n  end\nend\nmark(1)\n\nprivate def mark(name)\n  name + 100\nend\nprivate LIMIT = VALUE\nputs LIMIT\n"
  other_file = "macro mark(x)\n  #{bounded_text}\n  y = {{x}}\nend\n\nprivate def mark(x)\n  x + 1\nend\n"
  sample = "class Sample\n  def original : Int32\n    1\n  end\nend\nputs Sample.new.original\n"
  bounded_sample = "class Sample\n  BEFORE\n  def original(x : Int32) : Int32\n    x\n  end\nend\nputs Sample.new.original(1)\n"
  spare = "  def spare(z : Int32) : Int32\n    z\n  end\n\n  def original"
  requires = "require \"./helper\"\nrequire \"./routes\"\n"
  edits = {
    "a body that names an alias of an alias, beside another annotation"  => {"main.cr", tree.sub("PARAMETER", "@[Deprecated] n : Int32").sub("BODY", "0"), "  0\n", "  Children.new(n).size\n", HELPER, "1\n"},
    "the same body without an annotation"                                => {"main.cr", tree.sub("PARAMETER", "n : Int32").sub("BODY", "0"), "  0\n", "  Children.new(n).size\n", HELPER, "1\n"},
    "an annotation reached by an alias declared below it"                => {"main.cr", wire, "\"z\"", "\"y\"", HELPER, "{\"y\":1}\n"},
    "a top-level block that calls a macro that writes @[Bounds]"         => {"routes.cr", "puts 5\n", "puts 5\n", "run { mark(1) }\n", block_files, nil},
    "a typeof of that call in a top-level block"                         => {"routes.cr", "puts 5\n", "puts 5\n", "run { typeof(mark(1)) }\n", block_files, nil},
    "a typeof of a call that reaches the method the block runs with"     => {"routes.cr", "puts 5\n", "puts 5\n", "configure do\n  list = [] of typeof(mark(1))\n  list << 3\n  puts list\nend\n", method_of_foo, "[3]\n"},
    "a call through a free variable that has the name of a class"        => {"main.cr", free_variable.sub("BODY", "7"), "forall T\n  7", "forall T\n  T.limits", HELPER, "7\n"},
    "a private constant whose value calls a private method"              => {"main.cr", constant.sub("VALUE", "101"), "LIMIT = 101", "LIMIT = mark(1)", HELPER, "101\n"},
    "a method with the name of a macro"                                  => {"main.cr", "macro spare\nend\n\n#{sample}", "class Sample\n", "class Sample\n  def spare : Int32\n    2\n  end\n\n", HELPER, "1\n"},
    "a method added with @[Bounds] on its parameter"                     => {"main.cr", sample, "class Sample\n", "class Sample\n  def spare(#{bounded_text} x : Int32) : Int32\n    x\n  end\n\n", HELPER, nil},
    "a class method added with @[Bounds] on its parameter"               => {"main.cr", sample, "class Sample\n", "class Sample\n  def self.spare(#{bounded_text} x : Int32) : Int32\n    x\n  end\n\n", HELPER, nil},
    "a method added below @[Bounds] and macro code that writes nothing"  => {"main.cr", bounded_sample.sub("BEFORE", "#{bounded_text}\n  {% if flag?(:never) %}\n    puts 1\n  {% end %}"), "  def original", spare, HELPER, nil},
    "a method added below a macro call that writes @[Bounds]"            => {"main.cr", "macro limits\n  #{bounded_text}\nend\n\n#{bounded_sample.sub("BEFORE", "limits")}", "  def original", spare, HELPER, nil},
    "a method removed below a macro call that writes @[Bounds]"          => {"main.cr", "macro limits\n  #{bounded_text}\nend\n\n#{bounded_sample.sub("BEFORE", "limits").sub("  def original", "  def spare(x : Int32) : Int32\n    x\n  end\n\n  def original").sub("original(x : Int32)", "original(y : Int32)").sub("    x\n  end\nend", "    y\n  end\nend")}", "  def spare(x : Int32) : Int32\n    x\n  end\n\n", "", HELPER, nil},
    "that call, in a method the program calls"                           => {"main.cr", "require \"./helper\"\n\nprivate def go\n  1\nend\ngo\n", "  1\n", "  mark(1)\n", other_file, nil},
    "a call to a macro of a file whose private method has the same name" => {"main.cr", "require \"./helper\"\n\nprivate def go\n  1\nend\n", "  1\n", "  mark(1)\n", other_file, ""},
  }

  it "keeps every bounds edit independent of a live neighbor and its cleanup" do
    edits.size.should eq(16)
    edits.each_key do |edit|
      with_panel_project(edit) do |outer|
        saved = File.join(outer.directory, "main.cr")
        outer.write("main.cr", edit)
        File.read(saved).should eq(edit)
        edits.each_key do |neighbor|
          next if neighbor == edit
          directory = with_panel_project(neighbor) do |inner|
            inner.directory.should_not eq(outer.directory), "Each bounds edit needs a separate project directory"
            inner.write("main.cr", neighbor)
            File.read(saved).should eq(edit)
          end
          Dir.exists?(directory).should eq(!SPEC_TEMPFILE_CLEANUP)
          File.read(saved).should eq(edit)
        end
      end
    end
  end

  edits.each do |edit, (name, text, before, after, helper, printed_after)|
    it "answers as a fresh build after an edit: #{edit}" do
      with_panel_project(edit) do |project|
        project.write("helper.cr", helper)
        project.write("main.cr", requires)
        project.write(name, text)
        # The fresh build below is the comparison. The server's own fails for
        # any method added to or removed from a first build (#537).
        project.build(verify: false)[0].should be_success

        edited = text.sub(before, after)
        edited.should_not eq(text)
        project.write(name, edited)
        result, printed, _ = project.build(verify: false)
        printed.should eq(printed_after)
        fresh_env = {"CRYSTAL_CACHE_DIR" => File.join(project.directory, "fresh-cache")}
        fresh = capture_result_within([crystal, "build", "main.cr", "-o", "fresh"], env: fresh_env, chdir: project.directory)
        result.status.success?.should eq(fresh.status.success?)
        result.error.should eq(fresh.error)
        Process.capture_result(File.join(project.directory, "fresh")).output.should eq(printed) if printed
      end
    end
  end

  # A required file reaches the compiler the same way with and without
  # `--incremental`, so both commands are checked.
  it "refuses a @[Bounds] above a require or at the end of a required file, whatever the next file declares" do
    with_project("bounds-end-of-file") do |project|
      message = "@[Bounds] applies to methods"
      method = "def read(x : Int32) : Int32\n  x\nend\n"
      Dir.mkdir(File.join(project.directory, "parts"))
      {
        "at the end of the first file"       => {"require \"./parts/first\"\nrequire \"./parts/second\"\nputs read(1)\n", "@[Bounds(x: 1..2)]\n", method, false},
        "there, with one require for both"   => {"require \"./parts/*\"\nputs read(1)\n", "@[Bounds(x: 1..2)]\n", method, false},
        "there, with the method in the main" => {"require \"./parts/first\"\n#{method}puts read(1)\n", "@[Bounds(x: 1..2)]\n", "", false},
        "above a require"                    => {"@[Bounds(x: 1..2)]\nrequire \"./parts/second\"\nputs read(1)\n", "", method, false},
        "on the method"                      => {"require \"./parts/*\"\nputs read(1)\n", "", "@[Bounds(x: 1..2)]\n#{method}", true},
      }.each_value do |(main, first, second, accepted)|
        project.write("main.cr", main)
        project.write("parts/first.cr", first)
        project.write("parts/second.cr", second)
        [["build", "main.cr", "-o", "app"], ["build", "--incremental", "main.cr", "-o", "app"], ["docs", "main.cr", "-o", "docs", "--project-name=P", "--project-version=1"]].each do |arguments|
          result = capture_result_within([crystal, *arguments], env: {"CRYSTAL_CACHE_DIR" => File.join(project.directory, "cache")}, chdir: project.directory)
          result.status.success?.should eq(accepted)
          (result.output + result.error).should contain(message) unless accepted
        end
      end
    end
  end

  it "prunes dispatch again when a re-typed body creates a type that was left out" do
    with_project("infer-reuse-prune-dispatch") do |project|
      main = <<-CRYSTAL
        module Greeter
          abstract def greet : Int32
        end

        class Plain
          include Greeter

          def greet : Int32
            1
          end
        end

        class NeverMade
          include Greeter

          def greet : Int32
            2
          end
        end

        module Factory
          def self.make(list : Array(Greeter)) : Nil
            list << Plain.new
            nil
          end
        end

        list = [] of Greeter
        Factory.make(list)
        puts list.sum(&.greet)
        CRYSTAL
      project.write("main.cr", main)
      flags = ["-Dprune_dispatch"]
      expect_build(project, "1\n", reused: false, list_of_extra_args: flags)

      project.write("main.cr", main.sub("    list << Plain.new\n", "    list << NeverMade.new\n"))
      expect_build(project, "2\n", reused: true, list_of_extra_args: flags)

      project.write("main.cr", main)
      expect_build(project, "1\n", reused: true, list_of_extra_args: flags)
    end
  end

  it "types the whole program again for an edit to a method typed once for every instance of a generic class" do
    with_project("infer-reuse-generic-type-once") do |project|
      main = <<-MAIN
        abstract class Model
          def self.table : String
            "models"
          end
        end

        class Post < Model
          def self.table : String
            "posts"
          end
        end

        class User < Model
          def self.table : String
            "users"
          end
        end

        @[TypeBound(M, Model)]
        class Query(M)
          def initialize(@limit : Int32)
          end

          @[TypeOnce]
          def sql : String
            "FROM \#{M.table} LIMIT \#{@limit}"
          end
        end

        puts Query(Post).new(1).sql
        puts Query(User).new(2).sql

        MAIN
      project.write("main.cr", main)
      expect_build(project, "FROM posts LIMIT 1\nFROM users LIMIT 2\n", reused: false)

      # The one copy serves both instances; a new body may no longer be right
      # for every instance, so the program is typed fresh.
      project.write("main.cr", main.sub("LIMIT \#{@limit}", "TOP \#{@limit}"))
      report = expect_build(project, "FROM posts TOP 1\nFROM users TOP 2\n", reused: false)
      report["reason"].as_s.should contain("typed once for every instance")
    end
  end

  it "types the top-level code of an edited routes-like file alone" do
    with_tempfile("infer-reuse-top-level") do |directory|
      project = InferReuseProject.new(directory)
      begin
        project.write("main.cr", <<-CRYSTAL)
          class Registry
            @@list_of_paths = [] of String

            def self.draw(&) : Nil
              with new yield
            end

            def add(path : String) : Nil
              @@list_of_paths << path
            end

            def self.list_of_paths : Array(String)
              @@list_of_paths
            end
          end

          require "./routes"

          puts Registry.list_of_paths.join(",")

          CRYSTAL
        routes = "Registry.draw do\n  add \"/a\"\n  add \"/b\"\nend\n"
        project.write("routes.cr", routes)
        expect_build(project, "/a,/b\n", reused: false)

        project.write("routes.cr", routes.sub("  add \"/a\"\n", "  add \"/c\"\n  add \"/a\"\n"))
        report = expect_build(project, "/c,/a,/b\n", reused: true)
        report["reason"].as_s.should contain("top-level code of 1 files typed again")

        # A constant in the file types the whole program again.
        project.write("routes.cr", "EXTRA = \"/e\"\n" + routes)
        report = expect_build(project, "/a,/b\n", reused: false)
        report["reason"].as_s.should contain("assigns EXTRA")
      ensure
        project.stop_servers
      end
    end
  end

  it "takes in a new file a glob require finds, when it only declares new types" do
    with_tempfile("infer-reuse-new-file") do |directory|
      project = InferReuseProject.new(directory)
      begin
        Dir.mkdir_p(File.join(directory, "models"))
        project.write("models/person.cr", <<-CRYSTAL)
          class Person
            getter first_name : String

            def initialize(@first_name : String)
            end
          end
          CRYSTAL
        main = <<-CRYSTAL
          require "./models/**"

          class Greeter
            def greet(person : Person) : String
              "Hello \#{person.first_name}"
            end
          end

          puts Greeter.new.greet(Person.new("Ada"))

          # A macro that asks for another name does not see a new type.
          {% if @top_level.has_constant?("Unrelated") %}
            puts "unrelated"
          {% end %}

          CRYSTAL
        project.write("main.cr", main)
        expect_build(project, "Hello Ada\n", reused: false)

        project.write("models/person_label.cr", <<-CRYSTAL)
          struct PersonLabel
            def initialize(@person : Person)
            end

            def to_s(io : IO) : Nil
              io << "label: " << @person.first_name
            end
          end
          CRYSTAL
        project.write("main.cr", main.sub(%("Hello \#{person.first_name}"), %("Hello \#{PersonLabel.new(person)}")))
        report = expect_build(project, "Hello label: Ada\n", reused: true)
        report["reason"].as_s.should contain("1 new files")

        # The next edit compares with the file the server took in.
        project.write("main.cr", main.sub(%("Hello \#{person.first_name}"), %("Hi \#{PersonLabel.new(person)}")))
        expect_build(project, "Hi label: Ada\n", reused: true)
      ensure
        project.stop_servers
      end
    end
  end

  it "types the whole program again for a new file of a name a macro asked for" do
    with_tempfile("infer-reuse-new-file-asked") do |directory|
      project = InferReuseProject.new(directory)
      begin
        Dir.mkdir_p(File.join(directory, "models"))
        project.write("models/person.cr", "class Person\n  def name : String\n    \"Ada\"\n  end\nend\n")
        # The macro runs when the method is typed, after every type is
        # declared, so a new PersonBadge changes what it writes.
        main = <<-CRYSTAL
          require "./models/**"

          def badge_note : String
            {% if @top_level.has_constant?("PersonBadge") %}
              "badge"
            {% else %}
              "none"
            {% end %}
          end

          puts badge_note
          puts Person.new.name

          CRYSTAL
        project.write("main.cr", main)
        expect_build(project, "none\nAda\n", reused: false)

        project.write("models/person_badge.cr", "struct PersonBadge\n  def text : String\n    \"badge\"\n  end\nend\n")
        project.write("main.cr", main.sub("puts Person.new.name", "puts Person.new.name.upcase"))
        report = expect_build(project, "badge\nADA\n", reused: false)
        report["reason"].as_s.should contain("which a macro asked")
      ensure
        project.stop_servers
      end
    end
  end

  it "types the whole program again for a new file that reopens a type" do
    with_tempfile("infer-reuse-new-file-reopen") do |directory|
      project = InferReuseProject.new(directory)
      begin
        Dir.mkdir_p(File.join(directory, "models"))
        project.write("models/person.cr", "class Person\n  def name : String\n    \"Ada\"\n  end\nend\n")
        project.write("main.cr", "require \"./models/**\"\n\nputs Person.new.name\n")
        expect_build(project, "Ada\n", reused: false)

        project.write("models/person_more.cr", "class Person\n  def other : String\n    \"Bob\"\n  end\nend\n")
        report = expect_build(project, "Ada\n", reused: false)
        report["reason"].as_s.should contain("which the program has")
      ensure
        project.stop_servers
      end
    end
  end
end

# Yields a new TMPDIR for one build, short enough that the build server's
# socket stays in it (a Unix socket address holds about 100 bytes), and
# removes it afterwards.
private def with_build_server_tmpdir(&)
  tmpdir = File.join(Dir.tempdir, "c#{Random::Secure.hex(3)}")
  Dir.mkdir(tmpdir, 0o700)
  begin
    yield tmpdir
  ensure
    FileUtils.rm_rf(tmpdir)
  end
end

private def build_server_env(project : InferReuseProject, tmpdir : String, idle_seconds : Int32) : Hash(String, String)
  {
    "CRYSTAL_CACHE_DIR"                 => File.join(project.directory, "cache"),
    "CRYSTAL_INFER_REUSE"               => "1",
    "CRYSTAL_INFER_SERVER_IDLE_SECONDS" => idle_seconds.to_s,
    "TMPDIR"                            => tmpdir,
  }
end

describe "`crystal build --incremental` with the build server's private folder" do
  it "builds without the build server, with a warning, when the build server's folder lets other users in" do
    with_build_server_tmpdir do |tmpdir|
      folder = File.join(tmpdir, "crystal-infer-#{LibC.getuid}")
      Dir.mkdir(folder)
      File.chmod(folder, 0o777)
      with_project("infer-reuse-open-folder") do |project|
        result = capture_result_within([crystal, "build", "--incremental", "main.cr", "-o", "app"],
          env: build_server_env(project, tmpdir, 120), chdir: project.directory)
        result.should be_success
        result.error.should contain("Warning: building without the build server: #{folder} is not a private folder of this user (other users have access to it (mode 777))")
        Process.capture_result(File.join(project.directory, "app")).output.should eq("Hello world\n11\n0\n")
        Dir.children(folder).should be_empty
      end
    end
  end

  it "keeps its socket, pid file and log at mode 0600 in a folder of mode 0700, and deletes all three when it has been idle" do
    with_build_server_tmpdir do |tmpdir|
      folder = File.join(tmpdir, "crystal-infer-#{LibC.getuid}")
      with_project("infer-reuse-private-files") do |project|
        result = capture_result_within([crystal, "build", "--incremental", "main.cr", "-o", "app"],
          env: build_server_env(project, tmpdir, 1), chdir: project.directory)
        result.should be_success
        (File.info(folder, follow_symlinks: false).permissions.value & 0o777).should eq(0o700)

        list_of_names = Dir.children(folder)
        socket_name = list_of_names.find(&.ends_with?(".sock")) || fail("no socket in #{folder}: #{list_of_names}")
        {socket_name, "#{socket_name}.pid", "#{socket_name}.log"}.each do |name|
          path = File.join(folder, name)
          (File.info(path, follow_symlinks: false).permissions.value & 0o777).should eq(0o600)
        end

        deadline = Time.instant + 30.seconds
        until Dir.children(folder).empty?
          fail "the idle build server left #{Dir.children(folder)} in #{folder}" if Time.instant > deadline
          sleep 200.milliseconds
        end
      end
    end
  end
end
