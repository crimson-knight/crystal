require "./spec_helper"

# A `crystal run` of the empty-prelude hello world whose link stops until
# the spec lets it go: the linker (`CC`) links, touches `linked` in
# *work_directory*, then waits for `release` there (up to five minutes).
private class StalledLinkRun
  getter cache_directory : String
  getter temporary_directory : String
  getter output = IO::Memory.new
  getter process : Process

  # Starts the run. *list_of_ignored_signals* are ignored in the compiler
  # from its start, as `trap "" INT` in a script does. *list_of_options*
  # go to `crystal run`.
  def initialize(@work_directory : String, *, list_of_ignored_signals : Array(Signal) = [] of Signal, list_of_options : Array(String) = [] of String)
    @cache_directory = File.join(@work_directory, "cache")
    @temporary_directory = File.join(@work_directory, "tmp")
    Dir.mkdir_p(@cache_directory)
    Dir.mkdir_p(@temporary_directory)
    linker = File.join(@work_directory, "cc")
    File.write(linker, <<-SH)
      #!/bin/sh
      cc "$@" || exit $?
      touch #{Process.quote_posix(linked_path)}
      # Let go of the compiler's output, which then ends with the compiler.
      exec < /dev/null > /dev/null 2>&1
      tries=0
      while [ ! -f #{Process.quote_posix(release_path)} ] && [ $tries -lt 3000 ]; do sleep 0.1; tries=$((tries + 1)); done
      SH
    File.chmod(linker, 0o755)

    # `exec` keeps the ignored signals for the compiler.
    command = list_of_ignored_signals.empty? ? %(exec "$@") : %(trap "" #{list_of_ignored_signals.join(' ', &.to_s.lchop("SIG"))}; exec "$@")
    @process = Process.new("/bin/sh", ["-c", command, "sh", crystal, "run", *list_of_options, "--prelude=empty", fixture_path("empty-hello-world.cr")],
      env: {"CRYSTAL_CACHE_DIR" => @cache_directory, "TMPDIR" => @temporary_directory, "CC" => linker},
      input: Process::Redirect::Close, output: @output, error: @output)
  end

  def linked_path : String
    File.join(@work_directory, "linked")
  end

  def release_path : String
    File.join(@work_directory, "release")
  end

  # Waits until the program is linked, and fails when the compiler ended
  # first.
  def wait_for_link : Nil
    deadline = Time.instant + 300.seconds
    until File.exists?(linked_path) || Time.instant > deadline || @process.terminated?
      sleep 100.milliseconds
    end
    File.exists?(linked_path).should be_true
  end

  # Lets the linker end and waits for the compiler.
  def release_and_wait : Process::Status
    File.write(release_path, "")
    @process.wait
  end

  def list_of_reserved_names : Array(String)
    Dir.children(@cache_directory).select(&.starts_with?("crystal-run-"))
  end

  def list_of_throwaway_directories : Array(String)
    Dir.children(@temporary_directory).select(&.starts_with?("crystal-straight-through-"))
  end
end

describe "`crystal run` stopped by a signal" do
  {% unless flag?(:win32) %}
    {Signal::INT, Signal::TERM}.each do |signal|
      it "goes on after #{signal} when it was started with #{signal} ignored" do
        with_tempfile("ignored-#{signal.value}") do |work_directory|
          run = StalledLinkRun.new(work_directory, list_of_ignored_signals: [signal])
          begin
            run.wait_for_link
            run.process.signal(signal)
            sleep 1.second
            run.process.terminated?.should be_false
          ensure
            status = run.release_and_wait
          end

          status.success?.should be_true
          run.output.to_s.should contain("hello world")
          run.list_of_reserved_names.should be_empty
        end
      end
    end

    it "deletes its executable on SIGTERM when it was started with only SIGINT ignored" do
      with_tempfile("ignored-int-only") do |work_directory|
        run = StalledLinkRun.new(work_directory, list_of_ignored_signals: [Signal::INT])
        begin
          run.wait_for_link
          run.list_of_reserved_names.should_not be_empty
          run.process.signal(Signal::TERM)
          status = run.process.wait
        ensure
          File.write(run.release_path, "")
        end

        status.exit_signal?.should eq(Signal::TERM)
        run.list_of_reserved_names.should be_empty
      end
    end

    {Signal::INT, Signal::TERM}.each do |signal|
      it "deletes its executable and its throwaway directory on #{signal} during a --straight-through link" do
        with_tempfile("straight-through-#{signal.value}") do |work_directory|
          run = StalledLinkRun.new(work_directory, list_of_options: ["--straight-through"])
          begin
            run.wait_for_link
            run.list_of_reserved_names.should_not be_empty
            run.list_of_throwaway_directories.should_not be_empty
            run.process.signal(signal)
            status = run.process.wait
          ensure
            File.write(run.release_path, "")
          end

          status.exit_signal?.should eq(signal)
          run.list_of_reserved_names.should be_empty
          run.list_of_throwaway_directories.should be_empty
        end
      end
    end
  {% end %}
end
