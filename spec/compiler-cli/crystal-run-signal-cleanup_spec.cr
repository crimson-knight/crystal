require "./spec_helper"

# A `crystal run` that the spec sends signals to. The compiler runs with its
# own cache directory and temporary directory inside *work_directory*, and
# with `SIGNAL_MARKER_DIRECTORY` naming *work_directory*, where the linker
# and the program leave marker files and the spec writes `release`.
private class SignaledRun
  getter cache_directory : String
  getter temporary_directory : String
  getter output = IO::Memory.new
  getter process : Process
  @status : Process::Status?

  # Starts `crystal run` of *program_path* with *list_of_options*.
  # *list_of_ignored_signals* are ignored in the compiler from its start, as
  # `trap "" INT` in a script does. With *stalled_link*, the linker (`CC`)
  # links, leaves `linked`, then waits for `release` (up to five minutes).
  def initialize(@work_directory : String, *, program_path : String, list_of_options : Array(String) = [] of String,
                 list_of_ignored_signals : Array(Signal) = [] of Signal, stalled_link : Bool = false)
    @cache_directory = File.join(@work_directory, "cache")
    @temporary_directory = File.join(@work_directory, "tmp")
    Dir.mkdir_p(@cache_directory)
    Dir.mkdir_p(@temporary_directory)
    env = {"CRYSTAL_CACHE_DIR" => @cache_directory, "TMPDIR" => @temporary_directory, "SIGNAL_MARKER_DIRECTORY" => @work_directory}
    env["CC"] = write_stalled_linker if stalled_link

    # The probe starts a session before the shell can spawn anything. Both
    # execs preserve the pid, and the shell passes ignored signals on.
    command = list_of_ignored_signals.empty? ? %(exec "$@") : %(trap "" #{list_of_ignored_signals.join(' ')}; exec "$@")
    @process = Process.new(signal_cleanup_probe, ["run", "-c", command, "sh", crystal, "run", *list_of_options, program_path],
      env: env, input: Process::Redirect::Close, output: @output, error: @output)
  end

  private def write_stalled_linker : String
    linker = File.join(@work_directory, "cc")
    File.write(linker, <<-SH)
      #!/bin/sh
      cc "$@" || exit $?
      # The compiler can delete its working directory on a signal. Wait in
      # the fixture directory and keep stdout open so the spec drains this
      # linker before removing the release file.
      cd #{Process.quote_posix(@work_directory)} || exit 1
      touch linked
      tries=0
      while [ ! -f release ] && [ $tries -lt 3000 ]; do sleep 0.1; tries=$((tries + 1)); done
      [ -f release ] && touch linker-released
      SH
    File.chmod(linker, 0o755)
    linker
  end

  def marker_path(name : String) : String
    File.join(@work_directory, name)
  end

  # Waits until the marker *name* appears, and fails when the compiler
  # ended first.
  def wait_for(name : String) : Nil
    deadline = Time.instant + 300.seconds
    until File.exists?(marker_path(name)) || Time.instant > deadline || @process.terminated?
      sleep 100.milliseconds
    end
    File.exists?(marker_path(name)).should be_true
  end

  def signal(signal : Signal) : Nil
    Process.pgid(@process.pid).should eq(@process.pid)
    @process.signal(signal)
  end

  # Writes `release`, which lets the linker or the program end.
  def release : Nil
    File.write(marker_path("release"), "")
  end

  # Waits for the compiler once and returns how it ended.
  def status : Process::Status
    @status ||= @process.wait
  end

  # Waits for the compiler to end before releasing the linker. The linker
  # keeps stdout open, so reading to EOF must come after the release.
  def status_after_signal : Process::Status
    deadline = Time.instant + 60.seconds
    until @process.terminated? || Time.instant > deadline
      sleep 50.milliseconds
    end
    @process.terminated?.should be_true
    File.exists?(marker_path("linker-released")).should be_false
    release
    result = status
    File.exists?(marker_path("linker-released")).should be_true
    result
  end

  # Releases the linker and the program, stops the compiler when it still
  # runs, and reaps it, so nothing outlives the example.
  def stop : Nil
    release
    @process.terminate(graceful: false) unless @process.terminated?
    status
  rescue RuntimeError
    # The compiler ended between the check and the signal.
    status
  end

  def list_of_reserved_names : Array(String)
    Dir.children(@cache_directory).select(&.starts_with?("crystal-run-"))
  end

  def list_of_throwaway_directories : Array(String)
    Dir.children(@temporary_directory).select(&.starts_with?("crystal-straight-through-"))
  end
end

# The empty-prelude hello world, whose link the spec stalls.
private def hello_world_options : Array(String)
  ["--prelude=empty"]
end

# Writes a program that leaves `program-started`, then waits for `release`
# and prints "program finished". SIGTERM or SIGHUP makes it leave
# `program-got-<signal>` and go on waiting.
private def write_waiting_program(work_directory : String) : String
  Dir.mkdir_p(work_directory)
  path = File.join(work_directory, "program.cr")
  File.write(path, <<-CRYSTAL)
    marker_directory = ENV["SIGNAL_MARKER_DIRECTORY"]
    {Signal::TERM, Signal::HUP}.each do |signal|
      signal.trap do |received|
        File.write(File.join(marker_directory, "program-got-\#{received}"), "")
      end
    end
    File.write(File.join(marker_directory, "program-started"), "")
    deadline = Time.instant + 300.seconds
    until File.exists?(File.join(marker_directory, "release")) || Time.instant > deadline
      sleep 100.milliseconds
    end
    puts "program finished"
    CRYSTAL
  path
end

describe "`crystal run` stopped by a signal while it links" do
  {% unless flag?(:win32) %}
    {Signal::INT, Signal::TERM, Signal::HUP}.each do |signal|
      it "goes on after #{signal} when it was started with #{signal} ignored" do
        with_tempfile("ignored-#{signal}") do |work_directory|
          run = SignaledRun.new(work_directory, program_path: fixture_path("empty-hello-world.cr"),
            list_of_options: hello_world_options, list_of_ignored_signals: [signal], stalled_link: true)
          begin
            run.wait_for("linked")
            run.signal(signal)
            sleep 1.second
            run.process.terminated?.should be_false
            run.release
            run.status.success?.should be_true
          ensure
            run.stop
          end

          run.output.to_s.should contain("hello world")
          run.list_of_reserved_names.should be_empty
        end
      end
    end

    it "deletes its executable on SIGTERM when it was started with only SIGINT ignored" do
      with_tempfile("ignored-int-only") do |work_directory|
        run = SignaledRun.new(work_directory, program_path: fixture_path("empty-hello-world.cr"),
          list_of_options: hello_world_options, list_of_ignored_signals: [Signal::INT], stalled_link: true)
        begin
          run.wait_for("linked")
          run.list_of_reserved_names.should_not be_empty
          run.signal(Signal::TERM)
          run.status_after_signal.exit_signal?.should eq(Signal::TERM)
        ensure
          run.stop
        end

        run.list_of_reserved_names.should be_empty
      end
    end

    it "deletes its executable on SIGHUP" do
      with_tempfile("hangup-while-linking") do |work_directory|
        run = SignaledRun.new(work_directory, program_path: fixture_path("empty-hello-world.cr"),
          list_of_options: hello_world_options, stalled_link: true)
        begin
          run.wait_for("linked")
          run.list_of_reserved_names.should_not be_empty
          run.signal(Signal::HUP)
          run.status_after_signal.exit_signal?.should eq(Signal::HUP)
        ensure
          run.stop
        end

        run.list_of_reserved_names.should be_empty
      end
    end

    {Signal::INT, Signal::TERM, Signal::HUP}.each do |signal|
      it "deletes its executable and its throwaway directory on #{signal} during a --straight-through link" do
        with_tempfile("straight-through-#{signal}") do |work_directory|
          run = SignaledRun.new(work_directory, program_path: fixture_path("empty-hello-world.cr"),
            list_of_options: hello_world_options + ["--straight-through"], stalled_link: true)
          begin
            run.wait_for("linked")
            run.list_of_reserved_names.should_not be_empty
            run.list_of_throwaway_directories.should_not be_empty
            run.signal(signal)
            run.status_after_signal.exit_signal?.should eq(signal)
          ensure
            run.stop
          end

          run.list_of_reserved_names.should be_empty
          run.list_of_throwaway_directories.should be_empty
        end
      end
    end
  {% end %}
end

describe "`crystal run` sent a signal while the program runs" do
  {% unless flag?(:win32) %}
    it "keeps a sibling in the spec's group alive when the run's group receives TERM" do
      with_tempfile("group-term") do |work_directory|
        sibling = Process.new("/bin/cat", input: Process::Redirect::Pipe)
        begin
          Process.pgid(sibling.pid).should eq(Process.pgid)
          run = SignaledRun.new(work_directory, program_path: write_waiting_program(work_directory))
          begin
            run.wait_for("program-started")
            # Only target a new group led by this child, even if isolation regresses.
            Process.pgid(run.process.pid).should eq(run.process.pid)
            run.process.pid.should_not eq(Process.pgid)
            Process.signal(Signal::TERM, -run.process.pid)
            run.wait_for("program-got-TERM")
            run.release
            run.status.success?.should be_true
            sibling.terminated?.should be_false
          ensure
            run.stop
          end
        ensure
          sibling.input.close
          sibling.wait.success?.should be_true
        end
      end
    end

    {Signal::TERM, Signal::HUP}.each do |signal|
      it "passes #{signal} on to the program, keeps its executable while it runs, then deletes it" do
        with_tempfile("forwarded-#{signal}") do |work_directory|
          run = SignaledRun.new(work_directory, program_path: write_waiting_program(work_directory))
          begin
            run.wait_for("program-started")
            list_of_names_while_running = run.list_of_reserved_names
            list_of_names_while_running.should_not be_empty
            {% if flag?(:darwin) %}
              list_of_names_while_running.any?(&.ends_with?(".dwarf")).should be_true
            {% end %}
            run.signal(signal)
            run.wait_for("program-got-#{signal}")

            # The program survived the signal, so it keeps its executable
            # and debug files until it ends.
            sleep 500.milliseconds
            run.process.terminated?.should be_false
            run.list_of_reserved_names.sort.should eq(list_of_names_while_running.sort)

            run.release
            run.status.success?.should be_true
          ensure
            run.stop
          end

          run.output.to_s.should contain("program finished")
          run.list_of_reserved_names.should be_empty
        end
      end

      it "keeps ignoring #{signal} while the program runs when it was started with #{signal} ignored" do
        with_tempfile("ignored-while-running-#{signal}") do |work_directory|
          run = SignaledRun.new(work_directory, program_path: write_waiting_program(work_directory),
            list_of_ignored_signals: [signal])
          begin
            run.wait_for("program-started")
            run.signal(signal)
            sleep 1.second
            run.process.terminated?.should be_false
            File.exists?(run.marker_path("program-got-#{signal}")).should be_false
            run.release
            run.status.success?.should be_true
          ensure
            run.stop
          end

          run.output.to_s.should contain("program finished")
          run.list_of_reserved_names.should be_empty
        end
      end
    end
  {% end %}
end

# Builds, once per spec run, a program that exercises `Crystal::SignalCleanup`
# in a session of its own. Its first argument picks the case. In "run" mode
# the rest are shell arguments. In "second-signal" the next argument names
# the marker directory.
private def signal_cleanup_probe : String
  directory = File.join(SPEC_TEMPFILE_PATH, "signal-cleanup-probe")
  probe = File.join(directory, "probe")
  return probe if File.exists?(probe)

  Dir.mkdir_p(directory)
  source = File.join(directory, "probe.cr")
  File.write(source, <<-CRYSTAL)
    require "compiler/crystal/signal_cleanup"

    lib LibC
      fun setsid : PidT
    end

    # A runner can terminate the whole group of an orphaned linker.
    raise RuntimeError.from_errno("setsid") if LibC.setsid == -1

    marker_directory = ARGV[1]? || "."
    case ARGV[0]
    when "run"
      Process.exec("/bin/sh", ARGV[1..])
    when "empty"
      Crystal::SignalCleanup.run_cleanups
      puts "returned"
    when "first-raises"
      Crystal::SignalCleanup.register do
        puts "first ran"
        raise File::Error.new("cannot delete", file: "throwaway")
      end
      Crystal::SignalCleanup.register { puts "second ran" }
      Crystal::SignalCleanup.run_cleanups
    when "twice"
      Crystal::SignalCleanup.register { puts "cleanup ran" }
      Crystal::SignalCleanup.run_cleanups
      Crystal::SignalCleanup.run_cleanups
    when "ignored"
      Signal::USR2.reset
      puts "default: \#{Crystal::SignalCleanup.ignored?(Signal::USR2)}"
      Signal::USR2.ignore
      puts "ignored: \#{Crystal::SignalCleanup.ignored?(Signal::USR2)}"
      Signal::USR2.trap { }
      puts "trapped: \#{Crystal::SignalCleanup.ignored?(Signal::USR2)}"
      puts "invalid: \#{Crystal::SignalCleanup.ignored?(Signal.new(999))}"
    when "second-signal"
      Crystal::SignalCleanup.register do
        File.write(File.join(marker_directory, "cleanup-started"), "")
        sleep 2.seconds
        File.write(File.join(marker_directory, "cleanup-finished"), "")
      end
      File.write(File.join(marker_directory, "ready"), "")
      sleep 300.seconds
    end
    CRYSTAL
  result = capture_result_within([crystal, "build", "-o", probe, source], limit: 300.seconds)
  fail "the probe did not build:\n#{result.output}\n#{result.error}" unless result.status.success?
  probe
end

# Waits until *path* exists, and fails when *process* ended first.
private def wait_for_file(path : String, process : Process) : Nil
  deadline = Time.instant + 60.seconds
  until File.exists?(path) || Time.instant > deadline || process.terminated?
    sleep 50.milliseconds
  end
  File.exists?(path).should be_true
end

describe "Crystal::SignalCleanup" do
  {% unless flag?(:win32) %}
    it "returns from run_cleanups with no cleanup registered" do
      result = Process.capture_result([signal_cleanup_probe, "empty"])

      result.should be_success
      result.output.should eq("returned\n")
    end

    it "runs the next cleanup when the first one raises File::Error" do
      result = Process.capture_result([signal_cleanup_probe, "first-raises"])

      result.should be_success
      result.output.should eq("first ran\nsecond ran\n")
    end

    it "runs each cleanup once when run_cleanups is called twice" do
      result = Process.capture_result([signal_cleanup_probe, "twice"])

      result.should be_success
      result.output.should eq("cleanup ran\n")
    end

    it "tells an ignored signal from one at its default, one that is trapped, and one that does not exist" do
      result = Process.capture_result([signal_cleanup_probe, "ignored"])

      result.should be_success
      result.output.should eq("default: false\nignored: true\ntrapped: false\ninvalid: false\n")
    end

    it "lets the cleanups finish when a second signal arrives while they run" do
      with_tempfile("second-signal") do |marker_directory|
        Dir.mkdir_p(marker_directory)
        probe = Process.new(signal_cleanup_probe, ["second-signal", marker_directory])
        begin
          wait_for_file(File.join(marker_directory, "ready"), probe)
          Process.pgid(probe.pid).should eq(probe.pid)
          probe.signal(Signal::INT)
          wait_for_file(File.join(marker_directory, "cleanup-started"), probe)
          probe.signal(Signal::TERM)
          status = probe.wait
        ensure
          probe.terminate(graceful: false) unless probe.terminated?
        end

        status.signal_exit?.should be_true
        File.exists?(File.join(marker_directory, "cleanup-finished")).should be_true
      end
    end
  {% end %}
end
