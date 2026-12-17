require "./spec_helper"

# A plain incremental build (no build server) keeps the previous executable
# when no file of the previous compilation changed. These are changes to the
# program that no such file shows.
private class IncrementalProject
  getter directory : String
  getter cache_directory : String

  def initialize(@directory : String, @cache_directory : String)
    Dir.mkdir_p(@directory)
  end

  def write(name : String, text : String) : Nil
    path = File.join(@directory, name)
    Dir.mkdir_p(File.dirname(path))
    File.write(path, text)
  end

  # Builds the given roots and returns the build result and what the program
  # printed (`nil` when the build failed).
  def build(extra_env : Hash(String, String) = {} of String => String, arguments : Array(String) = ["--incremental", "main.cr"]) : {Process::Result, String?}
    env = {"CRYSTAL_CACHE_DIR" => @cache_directory}.merge(extra_env)
    result = capture_result_within([crystal, "build", "--stats", *arguments, "-o", "app"],
      env: env, chdir: @directory)
    printed = result.status.success? ? Process.capture_result(File.join(@directory, "app")).output : nil
    {result, printed}
  end

  def build_stdin(text : String, list_of_extra_roots : Array(String), expected : String, extra_env : Hash(String, String) = {} of String => String) : Process::Result
    filename = File.join(File.realpath(@directory), "main.cr")
    result = Process.capture_result([crystal, "build", "--incremental", "--stats", "--stdin-filename", filename, *list_of_extra_roots, "-o", "app"],
      input: IO::Memory.new(text), env: {"CRYSTAL_CACHE_DIR" => @cache_directory}.merge(extra_env), chdir: @directory)
    result.should be_success
    Process.capture(File.join(@directory, "app")).should eq(expected)
    result
  end

  # Writes *text* to *name* and gives the file back the modification time
  # it had before.
  def write_keeping_mtime(name : String, text : String) : Nil
    path = File.join(@directory, name)
    modification_time = File.info(path).modification_time
    File.write(path, text)
    File.utime(modification_time, modification_time, path)
    File.info(path).modification_time.should eq(modification_time)
  end
end

private NO_CHANGES_LINE = "No source changes detected"

# Builds and expects *printed*, compiled again (`rebuilt: true`) or the
# previous executable kept.
private def expect_build(project : IncrementalProject, printed : String, *, rebuilt : Bool,
                         extra_env : Hash(String, String) = {} of String => String,
                         arguments : Array(String) = ["--incremental", "main.cr"]) : Nil
  result, actual_printed = project.build(extra_env, arguments)
  result.should be_success
  if rebuilt
    result.output.should_not contain(NO_CHANGES_LINE)
  else
    result.output.should contain(NO_CHANGES_LINE)
  end
  actual_printed.should eq(printed)
end

describe "`crystal run --incremental` without an explicit output" do
  it "runs each restored-time edit directly in the cache and removes the temporary executable" do
    with_tempfile("run-project", "run-cache") do |directory, cache|
      project = IncrementalProject.new(directory, cache)
      project.write("src/main.cr", "")
      command = [crystal, "run", "--incremental", "src/main.cr"]
      env = {"CRYSTAL_CACHE_DIR" => cache}

      {"A", "B", "A"}.each do |value|
        project.write_keeping_mtime("src/main.cr", %(print "#{value}:", File.realpath(File.dirname(PROGRAM_NAME))\n))
        result = capture_result_within(command, env: env, chdir: directory)
        result.should be_success
        result.output.should eq("#{value}:#{File.realpath(cache)}")
        Dir.children(cache).any?(&.starts_with?("crystal-run-")).should be_false
      end
    end
  end
end

describe "`crystal build --incremental` without a build server" do
  it "builds again when a glob require finds a new file" do
    with_tempfile("glob-project", "glob-cache") do |project_dir, cache_dir|
      project = IncrementalProject.new(project_dir, cache_dir)
      project.write("main.cr", %(require "./parts/*"\nputs "main"\n))
      project.write("parts/a.cr", %(puts "a"\n))

      result, printed = project.build
      result.should be_success
      printed.should eq("a\nmain\n")

      result, printed = project.build
      result.output.should contain(NO_CHANGES_LINE)
      printed.should eq("a\nmain\n")

      project.write("parts/b.cr", %(puts "b"\n))
      result, printed = project.build
      result.should be_success
      result.output.should_not contain(NO_CHANGES_LINE)
      printed.should eq("a\nb\nmain\n")

      File.delete(File.join(project_dir, "parts", "a.cr"))
      result, printed = project.build
      result.should be_success
      result.output.should_not contain(NO_CHANGES_LINE)
      printed.should eq("b\nmain\n")
    end
  end

  it "builds again when a file a macro program reads changes" do
    with_tempfile("run-project", "run-cache") do |project_dir, cache_dir|
      project = IncrementalProject.new(project_dir, cache_dir)
      project.write("main.cr", %({{ run("./tools/generate", "data/greeting.txt") }}\n))
      project.write("tools/generate.cr", %(print "puts \#{File.read(ARGV[0]).strip.inspect}"\n))
      project.write("data/greeting.txt", "hello\n")

      result, printed = project.build
      result.should be_success
      printed.should eq("hello\n")

      result, printed = project.build
      result.output.should contain(NO_CHANGES_LINE)
      printed.should eq("hello\n")

      project.write("data/greeting.txt", "goodbye\n")
      result, printed = project.build
      result.should be_success
      result.output.should_not contain(NO_CHANGES_LINE)
      printed.should eq("goodbye\n")

      # Touching the input file without changing its content reuses the build.
      greeting_path = File.join(project_dir, "data/greeting.txt")
      File.touch(greeting_path, Time.utc + 10.seconds)
      result, printed = project.build
      result.should be_success
      result.output.should contain(NO_CHANGES_LINE)
      printed.should eq("goodbye\n")

      # Same-size edit with restored nanosecond mtime rebuilds.
      mtime_before = File.info(greeting_path).modification_time
      project.write("data/greeting.txt", "GOODBYE\n")
      File.utime(mtime_before, mtime_before, greeting_path)
      result, printed = project.build
      result.should be_success
      result.output.should_not contain(NO_CHANGES_LINE)
      printed.should eq("GOODBYE\n")
    end
  end

  it "compiles a macro program again when its source changes with its modification time kept" do
    with_tempfile("generator-project", "generator-cache") do |project_dir, cache_dir|
      project = IncrementalProject.new(project_dir, cache_dir)
      project.write("main.cr", %({{ run("./tools/generate") }}\n))
      project.write("tools/generate.cr", %(print "puts 1"\n))
      expect_build(project, "1\n", rebuilt: true)
      expect_build(project, "1\n", rebuilt: false)

      project.write_keeping_mtime("tools/generate.cr", %(print "puts 2"\n))
      expect_build(project, "2\n", rebuilt: true)
      expect_build(project, "2\n", rebuilt: false)
    end
  end

  it "checks helpers and macro reads outside the generator folder before reusing its executable" do
    with_tempfile("nested-project", "nested-cache") do |project_dir, cache_dir|
      project = IncrementalProject.new(project_dir, cache_dir)
      project.write("main.cr", %({{ run("./tools/render") }}\n))
      project.write("tools/render.cr", <<-CRYSTAL)
        require "../support/prefix"
        message = {{ read_file("config/message.txt") }}
        print "puts \#{(PREFIX + message).inspect}"
        CRYSTAL
      project.write("support/prefix.cr", %(PREFIX = "a"\n))
      project.write("config/message.txt", "1")
      expect_build(project, "a1\n", rebuilt: true)
      expect_build(project, "a1\n", rebuilt: false)

      project.write_keeping_mtime("config/message.txt", "2")
      expect_build(project, "a2\n", rebuilt: true)
      expect_build(project, "a2\n", rebuilt: false)
      project.write_keeping_mtime("support/prefix.cr", %(PREFIX = "b"\n))
      expect_build(project, "b2\n", rebuilt: true)
      expect_build(project, "b2\n", rebuilt: false)

      File.delete(File.join(project_dir, "config/message.txt"))
      result, printed = project.build
      result.status.success?.should be_false
      result.error.should contain("message.txt")
      printed.should be_nil
    end
  end

  it "builds again when a template's layout, a folder argument or the program's helper changes with its modification time kept" do
    with_tempfile("render-project", "render-cache") do |project_dir, cache_dir|
      project = IncrementalProject.new(project_dir, cache_dir)
      project.write("main.cr", %({{ run("./tools/render", "views/page.txt", "partials") }}\n))
      project.write("tools/render.cr", <<-CRYSTAL)
        require "./helper"
        page = File.read(ARGV[0]).strip
        layout = File.read(File.join(File.dirname(ARGV[0]), "layout.txt")).strip
        partials = Dir.children(ARGV[1]).sort.map { |name| File.read(File.join(ARGV[1], name)).strip }
        print "puts \#{(PREFIX + [layout, page, *partials].join(" ")).inspect}"
        CRYSTAL
      project.write("tools/helper.cr", %(PREFIX = "v1 "\n))
      project.write("views/page.txt", "page\n")
      project.write("views/layout.txt", "layout\n")
      project.write("partials/a.txt", "aaa\n")

      expect_build(project, "v1 layout page aaa\n", rebuilt: true)
      expect_build(project, "v1 layout page aaa\n", rebuilt: false)

      # The layout next to the template argument.
      project.write_keeping_mtime("views/layout.txt", "LAYOUT\n")
      expect_build(project, "v1 LAYOUT page aaa\n", rebuilt: true)

      # A file in the folder argument.
      project.write_keeping_mtime("partials/a.txt", "AAA\n")
      expect_build(project, "v1 LAYOUT page AAA\n", rebuilt: true)

      # A new file in the folder argument, dated before the last build.
      project.write("partials/b.txt", "bbb\n")
      a_day_ago = Time.utc - 1.day
      File.utime(a_day_ago, a_day_ago, File.join(project_dir, "partials", "b.txt"))
      expect_build(project, "v1 LAYOUT page AAA bbb\n", rebuilt: true)

      # A file the program requires, in its own folder.
      project.write_keeping_mtime("tools/helper.cr", %(PREFIX = "v2 "\n))
      expect_build(project, "v2 LAYOUT page AAA bbb\n", rebuilt: true)

      expect_build(project, "v2 LAYOUT page AAA bbb\n", rebuilt: false)
      File.delete(File.join(project_dir, "partials", "a.txt"))
      expect_build(project, "v2 LAYOUT page bbb\n", rebuilt: true)
      expect_build(project, "v2 LAYOUT page bbb\n", rebuilt: false)
    end
  end

  it "builds again when a file a macro program read changes while the program runs" do
    with_tempfile("race-project", "race-cache", "race-signals") do |project_dir, cache_dir, signal_dir|
      Dir.mkdir_p(signal_dir)
      project = IncrementalProject.new(project_dir, cache_dir)
      project.write("main.cr", %({{ run("./tools/slow", "data/value.txt") }}\n))
      # Reads its argument, says so, waits for the spec to edit the file,
      # and then prints what it read.
      project.write("tools/slow.cr", <<-CRYSTAL)
        text = File.read(ARGV[0]).strip
        signal_dir = ENV["CRYSTAL_SPEC_SIGNAL_DIR"]
        File.write(File.join(signal_dir, "read"), "")
        deadline = Time.instant + 60.seconds
        until File.exists?(File.join(signal_dir, "go")) || Time.instant > deadline
          sleep 10.milliseconds
        end
        print "puts \#{text.inspect}"
        CRYSTAL
      project.write("data/value.txt", "one\n")
      env = {"CRYSTAL_SPEC_SIGNAL_DIR" => signal_dir}

      finished = Channel({Process::Result, String?}).new(1)
      spawn { finished.send(project.build(env)) }
      deadline = Time.instant + 90.seconds
      until File.exists?(File.join(signal_dir, "read"))
        fail "the macro program never read its input" if Time.instant > deadline
        sleep 10.milliseconds
      end
      project.write_keeping_mtime("data/value.txt", "two\n")
      File.write(File.join(signal_dir, "go"), "")
      result, printed = finished.receive
      result.should be_success
      printed.should eq("one\n")

      # The build printed what the program read before the edit: the next
      # build compiles again.
      expect_build(project, "two\n", rebuilt: true, extra_env: env)
      expect_build(project, "two\n", rebuilt: false, extra_env: env)
    end
  end

  context "when the ordered compilation roots change" do
    it "drops a removed root even when its file is still present" do
      with_tempfile("removed-root", "root-cache") do |directory, cache|
        project = IncrementalProject.new(directory, cache)
        project.write("main.cr", %(print "a"\n))
        project.write("other.cr", %(print "b"\n))
        expect_build(project, "ab", rebuilt: true, arguments: %w[--incremental main.cr other.cr])
        expect_build(project, "a", rebuilt: true)
        expect_build(project, "a", rebuilt: false)
      end
    end

    it "preserves the order after the first root" do
      with_tempfile("reordered-roots", "root-cache") do |directory, cache|
        project = IncrementalProject.new(directory, cache)
        project.write("main.cr", %(print "a"\n))
        project.write("b.cr", %(print "b"\n))
        project.write("c.cr", %(print "c"\n))
        expect_build(project, "abc", rebuilt: true, arguments: %w[--incremental main.cr b.cr c.cr])
        expect_build(project, "acb", rebuilt: true, arguments: %w[--incremental main.cr c.cr b.cr])
        expect_build(project, "acb", rebuilt: false, arguments: %w[--incremental main.cr c.cr b.cr])
      end
    end

    it "distinguishes a required file from an explicit root" do
      with_tempfile("promoted-root", "root-cache") do |directory, cache|
        project = IncrementalProject.new(directory, cache)
        project.write("main.cr", %(require "./other"\nprint "a"\n))
        project.write("other.cr", %(print "b"\n))
        expect_build(project, "ba", rebuilt: true)
        expect_build(project, "ab", rebuilt: true, arguments: %w[--incremental main.cr other.cr])
        expect_build(project, "ba", rebuilt: true)
      end
    end
  end

  it "recompiles an ordinary generator as a host flag is added and removed" do
    with_tempfile("host-flags", "host-cache") do |directory, cache|
      project = IncrementalProject.new(directory, cache)
      project.write("main.cr", %({{ run("./tools/emit") }}\n))
      project.write("tools/emit.cr", %(print "puts ", {{ flag?(:custom) }}\n))
      expect_build(project, "false\n", rebuilt: true)
      expect_build(project, "true\n", rebuilt: true, arguments: %w[--incremental -Dcustom main.cr])
      expect_build(project, "true\n", rebuilt: false, arguments: %w[--incremental -Dcustom main.cr])
      expect_build(project, "false\n", rebuilt: true)
      expect_build(project, "false\n", rebuilt: false)
    end
  end

  it "refuses mixed output after two runs restore a sibling file before cache save" do
    with_tempfile("mixed-runs", "mixed-cache") do |directory, cache|
      project = IncrementalProject.new(directory, cache)
      project.write("main.cr", %({{ run("./tools/emit", "views/page") }}\n{{ run("./tools/emit", "views/page") }}\n))
      project.write("views/page", "")
      project.write("views/layout", "A")
      project.write("tools/emit.cr", <<-'CRYSTAL')
        path = File.join(File.dirname(ARGV[0]), "layout")
        stamp = File.info(path).modification_time
        text = File.read(path)
        File.write(path, text == "A" ? "B" : "A")
        File.utime(stamp, stamp, path)
        print "print ", text.inspect
        CRYSTAL
      layout = File.join(directory, "views/layout")
      stamp = File.info(layout).modification_time
      expect_build(project, "AB", rebuilt: true)
      File.read(layout).should eq("A")
      File.info(layout).modification_time.should eq(stamp)
      expect_build(project, "AB", rebuilt: true)
    end
  end

  it "keeps a failed optional read of an unrepresentable path nil in both builds" do
    with_tempfile("optional-nul", "optional-cache") do |directory, cache|
      project = IncrementalProject.new(directory, cache)
      project.write("main.cr", <<-'CRYSTAL')
        puts ({{ read_file?("bad\0path") }}).nil?
        CRYSTAL
      expect_build(project, "true\n", rebuilt: true, arguments: ["main.cr"])
      expect_build(project, "true\n", rebuilt: true)
      expect_build(project, "true\n", rebuilt: false)
    end
  end

  it "type-checks the frontend-only entry point with the backend disabled" do
    env = {"CRYSTAL_CONFIG_TARGET" => "aarch64-apple-darwin", "CRYSTAL_CONFIG_LLVM_VERSION" => "21.1.8",
           "LLVM_VERSION" => "21.1.8", "LLVM_TARGETS" => "WebAssembly", "LLVM_LDFLAGS" => ""}
    result = capture_result_within([crystal, "build", "src/compiler/frontend_main.cr", "--no-codegen", "-Dwithout_llvm"], env: env)
    result.should be_success
  end

  if {{ flag?(:unix) }}
    # POSIX resolves the link before walking to its parent. Keep a matching
    # file on the shorter path so a lexical comparison can falsely succeed.
    context "when a parent component follows a symbolic link" do
      it "checks the file a macro read through the link" do
        with_tempfile("linked-read", "linked-cache") do |directory, cache|
          project = IncrementalProject.new(directory, cache)
          project.write("main.cr", %(puts {{ read_file("route/../message.txt") }}\n))
          Dir.mkdir_p(File.join(directory, "actual/nested"))
          File.symlink("actual/nested", File.join(directory, "route"))
          project.write("message.txt", "one")
          project.write("actual/message.txt", "one")
          expect_build(project, "one\n", rebuilt: true)
          expect_build(project, "one\n", rebuilt: false)
          project.write_keeping_mtime("actual/message.txt", "two")
          expect_build(project, "two\n", rebuilt: true)
          expect_build(project, "two\n", rebuilt: false)
        end
      end

      it "checks the path of an absent file when it appears empty" do
        with_tempfile("linked-check", "linked-cache") do |directory, cache|
          project = IncrementalProject.new(directory, cache)
          project.write("main.cr", %(puts {{ file_exists?("route/../flag") }}\n))
          Dir.mkdir_p(File.join(directory, "actual/nested"))
          File.symlink("actual/nested", File.join(directory, "route"))
          expect_build(project, "false\n", rebuilt: true)
          expect_build(project, "false\n", rebuilt: false)
          project.write("actual/flag", "")
          expect_build(project, "true\n", rebuilt: true)
          File.delete(File.join(directory, "actual/flag"))
          expect_build(project, "false\n", rebuilt: true)
        end
      end

      it "observes the argument directory the generator opens" do
        with_tempfile("linked-argument", "linked-cache") do |directory, cache|
          project = IncrementalProject.new(directory, cache)
          project.write("main.cr", %({{ run("./tools/emit", "route/../data/value") }}\n))
          project.write("tools/emit.cr", %(print "puts " + File.read(ARGV[0]).inspect\n))
          Dir.mkdir_p(File.join(directory, "actual/nested"))
          File.symlink("actual/nested", File.join(directory, "route"))
          project.write("data/value", "one")
          project.write("actual/data/value", "one")
          expect_build(project, "one\n", rebuilt: true)
          expect_build(project, "one\n", rebuilt: false)
          project.write_keeping_mtime("actual/data/value", "two")
          expect_build(project, "two\n", rebuilt: true)
          expect_build(project, "two\n", rebuilt: false)
        end
      end
    end
  end

  context "when generator evidence and source paths overlap" do
    it "checks a newly preferred dependency outside the tool directory" do
      with_tempfile("preferred-source", "preferred-cache") do |directory, cache|
        project = IncrementalProject.new(directory, cache)
        project.write("main.cr", %({{ run("./tools/render") }}\n))
        project.write("tools/render.cr", %(require "../support/prefix"\nprint "print ", PREFIX\n))
        project.write("support/prefix/prefix.cr", "PREFIX = 1\n")
        expect_build(project, "1", rebuilt: true)
        expect_build(project, "1", rebuilt: false)
        project.write("support/prefix.cr", "PREFIX = 2\n")
        expect_build(project, "2", rebuilt: true)
        expect_build(project, "2", rebuilt: false)
        File.delete(File.join(directory, "support/prefix.cr"))
        expect_build(project, "1", rebuilt: true)
      end
    end

    it "changes only the first occurrence of a duplicated source root" do
      with_tempfile("duplicate-source", "duplicate-cache") do |directory, cache|
        project = IncrementalProject.new(directory, cache)
        project.write("main.cr", %(print "b"\n))
        project.build_stdin(%(print "a"\n), ["main.cr"], "ab")
        project.build_stdin(%(print "c"\n), ["main.cr"], "cb").output.should_not contain(NO_CHANGES_LINE)
      end
    end

    it "checks a generator's disk file even if stdin supplies the same filename" do
      with_tempfile("stdin-source", "stdin-cache") do |directory, cache|
        project = IncrementalProject.new(directory, cache)
        text = %(# A\n{{ run("./tools/render", "main.cr") }}\n)
        project.write("main.cr", text)
        project.write("tools/render.cr", %(print "print ", File.read(ARGV[0]).lines.first.inspect\n))
        project.build_stdin(text, [] of String, "# A")
        project.build_stdin(text, [] of String, "# A").output.should contain(NO_CHANGES_LINE)
        project.write_keeping_mtime("main.cr", text.sub("# A", "# B"))
        project.build_stdin(text, [] of String, "# B").output.should_not contain(NO_CHANGES_LINE)
        project.write_keeping_mtime("main.cr", text)
        project.build_stdin(text, [] of String, "# A").output.should_not contain(NO_CHANGES_LINE)
      end
    end

    if {{ flag?(:unix) }}
      it "keeps a trailing dot when a directory is replaced by a file and restored" do
        with_tempfile("dot-source", "dot-cache") do |directory, cache|
          project = IncrementalProject.new(directory, cache)
          project.write("main.cr", %(print {{ file_exists?("flag/.") }}\n))
          flag = File.join(directory, "flag")
          Dir.mkdir(flag)
          expect_build(project, "true", rebuilt: true)
          expect_build(project, "true", rebuilt: false)
          Dir.delete(flag)
          project.write("flag", "")
          expect_build(project, "false", rebuilt: true)
          File.delete(flag)
          Dir.mkdir(flag)
          expect_build(project, "true", rebuilt: true)
        end
      end
    end
  end

  context "when the caller changes what it selects" do
    it "checks a new preferred application require with both parsing modes" do
      {"0", "1"}.each do |parallel|
        with_tempfile("app-resolution", "cache-app-resolution") do |directory, cache|
          project = IncrementalProject.new(directory, cache)
          env = {"CRYSTAL_PARALLEL_PARSE" => parallel}
          project.write("main.cr", %(require "./support/prefix"\nprint PREFIX\n))
          project.write("support/prefix/prefix.cr", "PREFIX = 1\n")
          expect_build(project, "1", rebuilt: true, extra_env: env)
          expect_build(project, "1", rebuilt: false, extra_env: env)
          project.write("support/prefix.cr", "PREFIX = 2\n")
          expect_build(project, "2", rebuilt: true, extra_env: env)
          File.delete(File.join(directory, "support/prefix.cr"))
          expect_build(project, "1", rebuilt: true, extra_env: env)
        end
      end
    end

    it "resolves the original run query after adding and removing a preferred generator" do
      with_tempfile("run-resolution", "cache-run-resolution") do |directory, cache|
        project = IncrementalProject.new(directory, cache)
        project.write("main.cr", %({{ run("./tools/render") }}\n))
        project.write("tools/render/render.cr", %(print "print 1"\n))
        expect_build(project, "1", rebuilt: true)
        expect_build(project, "1", rebuilt: false)
        project.write("tools/render.cr", %(print "print 2"\n))
        expect_build(project, "2", rebuilt: true)
        File.delete(File.join(directory, "tools/render.cr"))
        expect_build(project, "1", rebuilt: true)
      end
    end

    it "keeps stdin independent from disk through persisted inference" do
      with_tempfile("stdin-persist", "cache-stdin-persist") do |directory, cache|
        project = IncrementalProject.new(directory, cache)
        env = {"CRYSTAL_INFER_PERSIST" => "1"}
        first = %(print "A"\n)
        second = %(print "B"\n)
        project.write("main.cr", first)
        project.build_stdin(first, [] of String, "A", env)
        project.build_stdin(second, [] of String, "B", env).output.should_not contain(NO_CHANGES_LINE)
        project.build_stdin(second, [] of String, "B", env).output.should contain(NO_CHANGES_LINE)
        project.build_stdin(first, [] of String, "A", env).output.should_not contain(NO_CHANGES_LINE)
      end
    end

    it "publishes executable evidence only after a real build" do
      with_tempfile("check-only", "cache-check-only") do |directory, cache|
        project = IncrementalProject.new(directory, cache)
        project.write("main.cr", %(print "A"\n))
        expect_build(project, "A", rebuilt: true)
        project.write_keeping_mtime("main.cr", %(print "B"\n))
        checked, printed = project.build(arguments: %w[--incremental --no-codegen main.cr])
        checked.should be_success
        printed.should eq("A")
        expect_build(project, "B", rebuilt: true)
        expect_build(project, "B", rebuilt: false)
      end
    end

    it "refuses missing caller fields one at a time before a restored-time edit" do
      with_tempfile("lost-evidence", "cache-lost-evidence") do |directory, cache|
        project = IncrementalProject.new(directory, cache)
        project.write("main.cr", %(print {{ read_file("data/text") }}\nprint {{ file_exists?("flag") }}\n{{ run("./tools/emit", "data/value") }}\n))
        project.write("tools/emit.cr", %(print "print ", File.read(ARGV[0]).inspect\n))
        project.write("data/text", "A")
        project.write("data/value", "1")
        expect_build(project, "Afalse1", rebuilt: true)
        expect_build(project, "Afalse1", rebuilt: false)
        path = Dir.glob(File.join(cache, "**", "incremental_cache.json")).first
        %w[macro_program_runs macro_read_files macro_file_checks].each do |field|
          complete = File.read(path)
          # Nested generator observations carry their own maps. Damage
          # only the last occurrence, which belongs to the application.
          key = %("#{field}":)
          index = complete.rindex(key) || fail "missing #{field} in the control"
          File.write(path, complete.byte_slice(0, index) + complete.byte_slice(index, complete.bytesize - index).sub(key, %("lost_#{field}":)))
          expect_build(project, "Afalse1", rebuilt: true)
          expect_build(project, "Afalse1", rebuilt: false)
        end
        complete = File.read(path)
        File.write(path, complete.sub(%("macro_program_runs":), %("lost_runs":)))
        project.write_keeping_mtime("data/value", "2")
        expect_build(project, "Afalse2", rebuilt: true)
      end
    end

    it "finishes nested generators whose filenames share the same cache folder" do
      with_tempfile("nested-collision", "cache-nested-collision") do |directory, cache|
        project = IncrementalProject.new(directory, cache)
        project.write("main.cr", %({{ run("./tools/a-b") }}\n))
        project.write("tools/a-b.cr", %(print "print ", {{ run("./a/b") }}\n))
        project.write("tools/a/b.cr", %(print "1"\n))
        expect_build(project, "1", rebuilt: true)
        project.write_keeping_mtime("tools/a/b.cr", %(print "2"\n))
        expect_build(project, "2", rebuilt: true)
        expect_build(project, "2", rebuilt: false)
      end
    end
  end
end

describe "#interpret_env" do
  it "compares a macro environment value between invocations" do
    with_tempfile("macro_lookup", "cache_lookup") do |directory, cache|
      project = IncrementalProject.new(directory, cache)
      project.write("main.cr", %(print {{ env("CRYSTAL_ENV_INPUT_TEST") || "missing" }}\n))
      expect_build(project, "before", rebuilt: true, extra_env: {"CRYSTAL_ENV_INPUT_TEST" => "before"})
      expect_build(project, "after", rebuilt: true, extra_env: {"CRYSTAL_ENV_INPUT_TEST" => "after"})
    end
  end
  context "at the boundary of an empty variable" do
    it "distinguishes empty from absent" do
      with_tempfile("macro_lookup", "cache_lookup") do |directory, cache|
        project = IncrementalProject.new(directory, cache)
        project.write("main.cr", %(print {{ env("CRYSTAL_ENV_INPUT_TEST") || "missing" }}\n))
        expect_build(project, "", rebuilt: true, extra_env: {"CRYSTAL_ENV_INPUT_TEST" => ""})
        expect_build(project, "", rebuilt: false, extra_env: {"CRYSTAL_ENV_INPUT_TEST" => ""})
      end
    end
  end
  context "just past the boundary when the variable disappears" do
    it "distinguishes empty from absent" do
      with_tempfile("macro_lookup", "cache_lookup") do |directory, cache|
        project = IncrementalProject.new(directory, cache)
        project.write("main.cr", %(print {{ env("CRYSTAL_ENV_INPUT_TEST") || "missing" }}\n))
        expect_build(project, "", rebuilt: true, extra_env: {"CRYSTAL_ENV_INPUT_TEST" => ""})
        result, printed = project.build
        result.should be_success
        result.output.should_not contain(NO_CHANGES_LINE)
        printed.should eq("missing")
      end
    end
  end
end

describe "stdin in CRYSTAL_OPTS" do
  it "keeps the current stdin text through both retained inference modes" do
    {"CRYSTAL_INFER_PERSIST", "CRYSTAL_INFER_REUSE"}.each do |mode|
      with_tempfile("defaults-#{mode}", "cache-defaults-#{mode}") do |directory, cache|
        project = IncrementalProject.new(directory, cache)
        project.write("main.cr", %(print "A"\n))
        env = {mode => "1", "CRYSTAL_OPTS" => "--stdin-filename main.cr", "CRYSTAL_CACHE_DIR" => cache}
        [{"A", false}, {"B", false}, {"B", true}, {"A", false}].each do |text, skipped|
          build = Process.capture_result([crystal, "build", "--incremental", "--stats", "-o", "app"],
            input: IO::Memory.new(%(print "#{text}"\n)), env: env, chdir: directory)
          build.should be_success
          build.output.includes?(NO_CHANGES_LINE).should eq(skipped)
          Process.capture(File.join(directory, "app")).should eq(text)
        end
        Dir.glob(File.join(cache, "**", "infer_program.bin")).should be_empty
      end
    end
  end
end

private REPEATED_SHELL_SOURCE = "print {{ `sh select.sh` }}\nprint {{ `sh select.sh` }}\n"

describe "generator input closure" do
  it "includes nested repository metadata in an explicit directory" do
    with_tempfile("metadata-tree", "cache-metadata-tree") do |directory, cache|
      project = IncrementalProject.new(directory, cache)
      project.write("tools/emit.cr", %(print "print ", File.read(File.join(ARGV[0], ".git", "HEAD")).inspect\n))
      project.write("main.cr", %({{ run("./tools/emit", "project") }}\n))
      project.write("project/.git/HEAD", "A")
      expect_build(project, "A", rebuilt: true)
      expect_build(project, "A", rebuilt: false)
      project.write_keeping_mtime("project/.git/HEAD", "B")
      expect_build(project, "B", rebuilt: true)
      project.write_keeping_mtime("project/.git/HEAD", "A")
      expect_build(project, "A", rebuilt: true)
      expect_build(project, "A", rebuilt: false)
    end
  end

  {% if flag?(:unix) %}
    it "checks the second invocation of a repeated command through restoration" do
      with_tempfile("command-pair", "cache-command-pair") do |directory, cache|
        project = IncrementalProject.new(directory, cache)
        project.write("select.sh", "if test -f turn; then rm turn; cat second; else touch turn; printf 7; fi\n")
        project.write("main.cr", REPEATED_SHELL_SOURCE)
        project.write("second", "7")
        expect_build(project, "77", rebuilt: true)
        expect_build(project, "77", rebuilt: false)
        project.write_keeping_mtime("second", "8")
        expect_build(project, "78", rebuilt: true)
        project.write_keeping_mtime("second", "7")
        expect_build(project, "77", rebuilt: true)
        expect_build(project, "77", rebuilt: false)
      end
    end
  {% end %}
end

describe ".parse_with_crystal_opts" do
  it "uses a named stdin source from the default options" do
    with_tempfile("stdin-options") do |directory|
      Dir.mkdir_p(directory)
      result = Process.capture_result([crystal, "build", "-o", "app"], input: IO::Memory.new("puts 719"),
        env: {"CRYSTAL_OPTS" => "--stdin-filename input.cr"}, chdir: directory)
      result.should be_success
      Process.capture(File.join(directory, "app")).should eq("719\n")
    end
  end

  context "at the boundary with empty default options" do
    it "reads the supplied source" do
      with_tempfile("empty-defaults", "cache-empty-defaults") do |directory, cache|
        project = IncrementalProject.new(directory, cache)
        project.write("main.cr", "puts 717")
        expect_build(project, "717\n", rebuilt: true, extra_env: {"CRYSTAL_OPTS" => ""})
      end
    end
  end

  context "just past the boundary with one positional default" do
    it "refuses the positional argument" do
      result = capture_result_within([crystal, "build", "--incremental"], env: {"CRYSTAL_OPTS" => "input.cr"})
      result.should be_failure
      result.status.success?.should be_false
      result.error.should contain("CRYSTAL_OPTS may not contain positional arguments")
    end
  end
end

private ROOT_LINK_CALL       = %({{ run("./tools/emit", "current") }}\n)
private COUNTER_SHELL_SOURCE = "print {{ `sh count.sh` }}\n"

private def with_command_sequence(&) : Nil
  with_tempfile("sequence", "cache-sequence") do |directory, cache|
    project = IncrementalProject.new(directory, cache)
    project.write("first", "7")
    project.write("last", "7")
    project.write("a.sh", "printf A >> trace; if test -f turn; then rm turn; cat last; else touch turn; cat first; fi\n")
    project.write("b.sh", "printf B >> trace; printf 1\n")
    project.write("main.cr", "print {{ `sh a.sh` }}\nprint {{ `sh b.sh` }}\nprint {{ `sh a.sh` }}\n")
    yield project, directory
  end
end

describe "#interpret_system" do
  it "uses each counter result once and skips a removed command" do
    with_tempfile("counter-inputs", "cache-counter") do |directory, cache|
      project = IncrementalProject.new(directory, cache)
      project.write("count.sh", "n=$(cat count); n=$((n+1)); echo $n > count; printf %s $n\n")
      project.write("count", "0\n")
      project.write("main.cr", COUNTER_SHELL_SOURCE)
      expect_build(project, "1", rebuilt: true)
      expect_build(project, "2", rebuilt: true)
      expect_build(project, "3", rebuilt: true)
      project.write("main.cr", "print 4\n")
      expect_build(project, "4", rebuilt: true)
      File.read(File.join(directory, "count")).should eq("3\n")
      expect_build(project, "4", rebuilt: false)
    end
  end

  it "checks a generator's sources before considering commands from the earlier tool" do
    with_tempfile("counter-generator", "cache-counter-tool") do |directory, cache|
      project = IncrementalProject.new(directory, cache)
      project.write("count.sh", "echo run >> observed; printf 7\n")
      project.write("tools/emit.cr", "print \"print \", {{ `sh count.sh` }}\n")
      project.write("main.cr", %({{ run("./tools/emit") }}\n))
      expect_build(project, "7", rebuilt: true)
      project.write("tools/emit.cr", %(print "print 8"\n))
      expect_build(project, "8", rebuilt: true)
      File.read(File.join(directory, "observed")).should eq("run\n")
    end
  end

  context "at the boundary with equal repeated results" do
    it "runs both occurrences in source order on a cache hit" do
      with_command_sequence do |project, directory|
        expect_build(project, "717", rebuilt: true)
        expect_build(project, "717", rebuilt: false)
        File.read(File.join(directory, "trace")).should eq("ABAABA")
      end
    end
  end

  context "just past the boundary with one divergent result" do
    it "consumes only the prefix that actually executed on the miss" do
      {"first", "last"}.each do |position|
        with_command_sequence do |project, directory|
          expect_build(project, "717", rebuilt: true)
          project.write_keeping_mtime(position, "8")
          result, printed = project.build
          result.should be_success
          result.output.should_not contain(NO_CHANGES_LINE)
          printed.should eq(position == "first" ? "817" : "718")
          File.read(File.join(directory, "trace")).should eq("ABAABA")
          project.write_keeping_mtime(position, "7")
          expect_build(project, "717", rebuilt: true)
          File.read(File.join(directory, "trace")).should eq("ABAABAABA")
        end
      end
    end
  end
end

{% if flag?(:unix) %}
  describe "symlink directory identity" do
    it "checks the argument link independently of its identical children" do
      with_tempfile("root-symlink", "cache-root-symlink") do |directory, cache|
        project = IncrementalProject.new(directory, cache)
        project.write("tools/emit.cr", %(print "print ", File.readlink(ARGV[0]).inspect\n))
        project.write("main.cr", ROOT_LINK_CALL)
        Dir.mkdir_p(File.join(directory, "a"))
        Dir.mkdir_p(File.join(directory, "b"))
        link = File.join(directory, "current")
        {"a", "b", "a"}.each do |target|
          File.delete?(link)
          File.symlink(target, link)
          expect_build(project, target, rebuilt: true)
          expect_build(project, target, rebuilt: false)
        end
      end
    end

    it "links to the physical parent across a symlink and parent traversal" do
      {false, true}.each do |handoff|
        with_tempfile("actual-output", "cache-actual-output") do |directory, cache|
          project = IncrementalProject.new(directory, cache)
          project.write("main.cr", "puts 719\n")
          project.write("app", "untouched")
          Dir.mkdir_p(File.join(directory, "actual", "nested"))
          File.symlink("actual/nested", File.join(directory, "route"))
          env = {"CRYSTAL_CACHE_DIR" => cache}
          command = [crystal, "build", "--incremental", "--stats", "--threads", "4"]
          command << "--no-object-stage-handoff" unless handoff
          command.concat(["main.cr", "-o", "route/../app"])
          result = capture_result_within(command, env: env, chdir: directory)
          result.should be_success
          result.output.includes?("object files were built and linked by a compiler process of their own").should eq(handoff)
          Process.capture(File.join(directory, "actual", "app")).should eq("719\n")
          File.read(File.join(directory, "app")).should eq("untouched")
          capture_result_within(command, env: env, chdir: directory).output.should contain(NO_CHANGES_LINE)
        end
      end
    end
  end
{% end %}
