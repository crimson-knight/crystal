# crystal: strict
require "./spec_helper"

{% skip_file unless flag?(:unix) %}

private class WatchSession
  @process : Process
  @log : String
  @finished : Bool = false

  def initialize(directory : String, flags : Array(String), limit : UInt16, workers : UInt8)
    @log = File.join(directory, "watch.log")
    env = {
      "CRYSTAL_CACHE_DIR" => File.join(directory, "cache"),
      "CRYSTAL_WORKERS"   => workers.to_s,
      "PATH"              => ENV["PATH"].split(':').select(&.starts_with?('/')).join(':'),
    }
    command = %q(ulimit -S -n "$1" && test "$(ulimit -S -n)" = "$1" || exit 125; shift; exec "$@")
    @process = File.open(@log, "w") do |log|
      Process.new("/bin/sh", ["-c", command, "watch", limit.to_s, crystal, "watch",
                              "--no-color", "--no-debug", "--no-dsymutil", "--threads", "2",
                              "--debounce", "20", "--poll-interval", "100", *flags],
        chdir: directory, env: env, input: Process::Redirect::Close, output: log, error: log)
    end
  end

  def wait_for(marker : String, count : UInt8 = 1_u8, *, within : Time::Span = 90.seconds) : String
    deadline = Time.instant + within
    loop do
      text = File.read(@log)
      return text if text.lines.count { |line| line.includes?(marker) } >= count
      if @process.terminated? || Time.instant > deadline || text.includes?("Error executing process:")
        fail "watch did not print #{marker.inspect} #{count} time(s):\n#{text}"
      end
      sleep 30.milliseconds
    end
  end

  def interrupt : String
    @process.signal(Signal::INT)
    deadline = Time.instant + 5.seconds
    until @process.terminated?
      fail "watch was still waiting after INT:\n#{File.read(@log)}" if Time.instant > deadline
      sleep 10.milliseconds
    end
    status = @process.wait
    @finished = true
    text = File.read(@log)
    status.exit_code.should eq(0_u8), text
    text.lines.count { |line| line.includes?("[watch] Interrupted, shutting down...") }.should eq(1_u8), text
    text.should_not contain("Bad file descriptor")
    text
  end

  def finish : Nil
    return if @finished
    @process.terminate(graceful: false) unless @process.terminated?
    @process.wait
  end
end

describe "crystal watch" do
  it "compiles the corrected entry after a failed first compile" do
    with_tempfile("watch-first-error") do |directory|
      Dir.mkdir(directory)
      source = File.join(directory, "corrected.cr")
      File.write(source, "value =\n")
      watch = WatchSession.new(directory, ["--poll", "corrected.cr"], 256_u16, 1_u8)
      begin
        watch.wait_for("Watching for changes...").should contain("Compilation failed")
        File.write(source, "STDOUT.puts \"recovered\"\n")
        watch.wait_for("[watch] Compiling ", 2_u8, within: 8.seconds)
        watch.wait_for("Watching for changes...", 2_u8).should contain("Compiled successfully")
        Process.capture(File.join(directory, "corrected")).should eq("recovered\n")
        watch.interrupt
      ensure
        watch.finish
      end
    end
  end

  it "launches the local executable outside PATH with its arguments and replaces it after an edit" do
    with_tempfile("watch program") do |directory|
      Dir.mkdir(directory)
      source = File.join(directory, "local_program.cr")
      pid_file = File.join(directory, "child")
      program = <<-CRYSTAL
        File.write("child", Process.pid.to_s)
        STDOUT.puts "first " + ARGV.first
        sleep 30.seconds

        CRYSTAL
      File.write(source, program)
      watch = WatchSession.new(directory, ["--poll", "--run", "local_program.cr", "--", "two words"], 256_u16, 1_u8)
      begin
        watch.wait_for("first two words")
        first = File.read(pid_file).to_i64
        Process.exists?(first).should be_true
        File.write(source, program.sub("first", "second"))
        watch.wait_for("second two words")
        second = File.read(pid_file).to_i64
        second.should_not eq(first)
        Process.exists?(first).should be_false
        watch.interrupt.should_not contain("Error executing process:")
        Process.exists?(second).should be_false
      ensure
        watch.finish
      end
    end
  end

  {% if flag?(:darwin) %}
    it "rebuilds on a required unit and the entry file with only 256 descriptors" do
      with_tempfile("watch-budget") do |directory|
        units = File.join(directory, "units")
        Dir.mkdir_p(units)
        320_u16.times do |index|
          File.write(File.join(units, "part#{index}.cr"), "module Unit#{index}\nend\n")
        end
        source = File.join(directory, "application.cr")
        executable = File.join(directory, "application")
        initial = "require \"./units/*\"\nSTDOUT.puts \"first\"\n"
        File.write(source, initial)
        watch = WatchSession.new(directory, ["application.cr"], 256_u16, 1_u8)
        begin
          log = watch.wait_for("Watching for changes...")
          log.should_not contain("Too many open files")
          Process.capture(executable).should eq("first\n")
          File.write(File.join(units, "part0.cr"), "STDOUT.puts \"required\"\n")
          watch.wait_for("Watching for changes...", 2_u8)
          Process.capture(executable).should eq("required\nfirst\n")
          File.write(source, initial.sub("first", "last"))
          watch.wait_for("Watching for changes...", 3_u8)
          Process.capture(executable).should eq("required\nlast\n")
          watch.interrupt.should_not contain("Too many open files")
        ensure
          watch.finish
        end
      end
    end

    {1_u8, 2_u8}.each do |workers|
      it "leaves an idle native wait once on INT with #{workers} worker(s)" do
        with_tempfile("native-watch-#{workers}") do |directory|
          Dir.mkdir(directory)
          File.write(File.join(directory, "idle.cr"), "STDOUT.puts \"ready\"\n")
          watch = WatchSession.new(directory, ["idle.cr"], 4096_u16, workers)
          begin
            watch.wait_for("Watching for changes...")
            watch.interrupt.should_not contain("kevent wait")
          ensure
            watch.finish
          end
        end
      end
    end
  {% end %}
end
