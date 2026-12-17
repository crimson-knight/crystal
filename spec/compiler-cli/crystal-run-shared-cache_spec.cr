require "./spec_helper"

# Writes `race.cr` into *directory*: a program that, as *role* "first",
# waits until the file `second-finished` appears in its marker directory,
# then prints its backtrace. Blank lines move the call for the "second"
# role, so the two programs differ and each backtrace names its own line.
# Returns the line of the call whose frame the backtrace must name.
private def write_race_program(directory : String, role : String) : Int32
  list_of_lines = [
    %(marker_directory = ENV["RACE_MARKER_DIRECTORY"]),
    %(File.write(File.join(marker_directory, "#{role}-ready"), "")),
    %(if "#{role}" == "first"),
    %(  finished_path = File.join(marker_directory, "second-finished")),
    %(  deadline = Time.instant + 300.seconds),
    %(  until File.exists?(finished_path) || Time.instant > deadline),
    %(    sleep 100.milliseconds),
    %(  end),
    %(end),
  ]
  list_of_lines.concat([""] * 7) if role == "second"
  list_of_lines.concat([
    %(def print_backtrace),
    %(  puts caller.join('\\n')),
    %(end),
    %(print_backtrace),
  ])
  Dir.mkdir_p(directory)
  File.write(File.join(directory, "race.cr"), list_of_lines.join('\n') + '\n')
  list_of_lines.size
end

# Writes an executable shell script at *path* that links with `cc`, as the
# compiler would, and then runs *after_link*.
private def write_linker_wrapper(path : String, after_link : String) : String
  File.write(path, <<-SH)
    #!/bin/sh
    cc "$@" || exit $?
    #{after_link}
    SH
  File.chmod(path, 0o755)
  path
end

# The marker decides success even on the final check. A successful sleep
# alone would let a serialized pair of links pass after the wait expires.
private def wait_for_second_link(marker : String, retries : UInt16) : String
  <<-SH
    tries=#{retries}
    until [ -f #{Process.quote_posix(marker)} ]; do
      if [ "$tries" -eq 0 ]; then
        echo 'timed out waiting for second link' >&2
        exit 1
      fi
      sleep 0.1
      tries=$((tries - 1))
    done
    SH
end

# Writes a spec file with *example_count* examples into *directory*. With
# *wait_for*, the first example waits (up to a minute) for that file.
private def write_counted_spec(directory : String, example_count : Int32, wait_for : String? = nil) : String
  Dir.mkdir_p(directory)
  path = File.join(directory, "counted_spec.cr")
  File.write(path, String.build do |io|
    io << %(require "spec"\n)
    example_count.times do |index|
      io << %(it "example #{index}" do\n)
      if wait_for && index == 0
        io << %(  deadline = Time.instant + 60.seconds\n)
        io << %(  until File.exists?(#{wait_for.inspect}) || Time.instant > deadline\n)
        io << %(    sleep 100.milliseconds\n)
        io << %(  end\n)
      end
      io << %(end\n)
    end
  end)
  path
end

describe "`crystal run` with a cache directory another run shares" do
  {% if flag?(:darwin) %}
    it "keeps each program's file and line numbers while the other run links and deletes its own" do
      pending! "dsymutil is not installed" unless Process.find_executable("dsymutil")

      with_tempfile("shared-cache") do |work_directory|
        cache_directory = File.join(work_directory, "cache")
        marker_directory = File.join(work_directory, "markers")
        Dir.mkdir_p(cache_directory)
        Dir.mkdir_p(marker_directory)
        first_call_line = write_race_program(File.join(work_directory, "first"), "first")
        second_call_line = write_race_program(File.join(work_directory, "second"), "second")
        env = {"CRYSTAL_CACHE_DIR" => cache_directory, "RACE_MARKER_DIRECTORY" => marker_directory}

        first_output = IO::Memory.new
        first_run = Process.new(crystal, ["run", File.join(work_directory, "first", "race.cr")], env: env,
          input: Process::Redirect::Close, output: first_output, error: first_output)
        begin
          # The second run starts once the first program runs.
          deadline = Time.instant + 300.seconds
          until File.exists?(File.join(marker_directory, "first-ready")) || Time.instant > deadline || first_run.terminated?
            sleep 100.milliseconds
          end
          File.exists?(File.join(marker_directory, "first-ready")).should be_true

          second_result = capture_result_within([crystal, "run", File.join(work_directory, "second", "race.cr")], env: env, limit: 300.seconds)
          second_result.should be_success
          second_result.output.should contain("race.cr:#{second_call_line}")
        ensure
          File.write(File.join(marker_directory, "second-finished"), "")
          first_status = first_run.wait
        end

        first_status.success?.should be_true
        first_output.to_s.should contain("race.cr:#{first_call_line}")
        Dir.children(cache_directory).select(&.starts_with?("crystal-run-")).should be_empty
      end
    end
  {% end %}
end

describe "`crystal spec` with a cache directory another run shares" do
  {% unless flag?(:win32) %}
    it "runs each spec file's own program when the other run links in between" do
      with_tempfile("shared-cache-spec") do |work_directory|
        cache_directory = File.join(work_directory, "cache")
        marker_directory = File.join(work_directory, "markers")
        Dir.mkdir_p(cache_directory)
        Dir.mkdir_p(marker_directory)
        first_linked = File.join(marker_directory, "first-linked")
        second_linked = File.join(marker_directory, "second-linked")
        first_finished = File.join(marker_directory, "first-finished")

        # The first run waits after its link until the second run has
        # linked, so the second link lands before the first program starts.
        first_linker = write_linker_wrapper(File.join(work_directory, "first-cc"), <<-SH)
          touch #{Process.quote_posix(first_linked)}
          #{wait_for_second_link(second_linked, 3000_u16)}
          SH
        second_linker = write_linker_wrapper(File.join(work_directory, "second-cc"), <<-SH)
          set -- #{Process.quote_posix(cache_directory)}/crystal-run-spec-*.tmp
          [ "$#" -eq 2 ] || exit 1
          touch #{Process.quote_posix(second_linked)}
          SH
        first_spec = write_counted_spec(File.join(work_directory, "first"), 3)
        second_spec = write_counted_spec(File.join(work_directory, "second"), 2, wait_for: first_finished)

        first_output = IO::Memory.new
        first_run = Process.new(crystal, ["spec", first_spec], chdir: File.dirname(first_spec),
          env: {"CRYSTAL_CACHE_DIR" => cache_directory, "CC" => first_linker},
          input: Process::Redirect::Close, output: first_output, error: first_output)
        begin
          deadline = Time.instant + 300.seconds
          until File.exists?(first_linked) || Time.instant > deadline || first_run.terminated?
            sleep 100.milliseconds
          end
          File.exists?(first_linked).should be_true, first_output.to_s
        rescue ex
          first_run.terminate(graceful: false) unless first_run.terminated?
          first_run.wait
          raise ex
        end

        second_output = IO::Memory.new
        second_run = Process.new(crystal, ["spec", second_spec], chdir: File.dirname(second_spec),
          env: {"CRYSTAL_CACHE_DIR" => cache_directory, "CC" => second_linker},
          input: Process::Redirect::Close, output: second_output, error: second_output)
        first_status = first_run.wait
        File.write(first_finished, "")
        second_status = second_run.wait

        first_output.to_s.should contain("3 examples, 0 failures")
        first_status.success?.should be_true
        second_output.to_s.should contain("2 examples, 0 failures")
        second_status.success?.should be_true
        Dir.children(cache_directory).select(&.starts_with?("crystal-run-")).should be_empty
      end
    end
  {% end %}
end

describe "#run" do
  it "executes eval from its reservation and removes it" do
    with_tempfile("eval-cache") do |cache|
      result = capture_result_within([crystal, "eval", "puts 457"], env: {"CRYSTAL_CACHE_DIR" => cache})
      result.should be_success
      result.output.should eq("457\n")
      Dir.children(cache).select(&.starts_with?("crystal-run-")).should be_empty
    end
  end

  context "at the boundary of the second link wait" do
    it "accepts the marker on the final check and on the first check" do
      pending! "requires a POSIX shell" if {{ flag?(:win32) }}
      with_tempfile("second-linked") do |marker|
        File.write(marker, "")
        Process.run("sh", ["-c", wait_for_second_link(marker, 0_u16)]).exit_code.should eq(0)
        Process.run("sh", ["-c", wait_for_second_link(marker, UInt16::MAX)]).exit_code.should eq(0)
      end
    end
  end

  context "just past the boundary of the second link wait" do
    it "fails the first wrapper with the timeout diagnostic" do
      pending! "requires a POSIX shell" if {{ flag?(:win32) }}
      with_tempfile("missing-marker") do |marker|
        errors = IO::Memory.new
        status = Process.run("sh", ["-c", wait_for_second_link(marker, 0_u16)], error: errors)
        status.success?.should be_false
        status.exit_code.should eq(1)
        errors.to_s.should eq("timed out waiting for second link\n")
      end
    end
  end
end

describe "`crystal run` stopped by a signal while it links" do
  {% unless flag?(:win32) %}
    {Signal::INT, Signal::TERM}.each do |signal|
      it "leaves no executable in the cache directory after #{signal}" do
        with_tempfile("signal-while-linking-#{signal.value}") do |work_directory|
          cache_directory = File.join(work_directory, "cache")
          Dir.mkdir_p(cache_directory)
          linked = File.join(work_directory, "linked")
          linker_pid_file = File.join(work_directory, "linker.pid")
          # The linker links, then stays until the spec stops it. It lets go
          # of the compiler's output, so the compiler's output ends with it.
          linker = write_linker_wrapper(File.join(work_directory, "cc"), <<-SH)
            echo $$ > #{Process.quote_posix(linker_pid_file)}
            touch #{Process.quote_posix(linked)}
            exec sleep 300 < /dev/null > /dev/null 2>&1
            SH

          output = IO::Memory.new
          compiler = Process.new(crystal, ["run", "--prelude=empty", fixture_path("empty-hello-world.cr")],
            env: {"CRYSTAL_CACHE_DIR" => cache_directory, "CC" => linker},
            input: Process::Redirect::Close, output: output, error: output)
          begin
            deadline = Time.instant + 300.seconds
            until File.exists?(linked) || Time.instant > deadline || compiler.terminated?
              sleep 100.milliseconds
            end
            File.exists?(linked).should be_true
            Dir.children(cache_directory).select(&.starts_with?("crystal-run-")).should_not be_empty

            Process.signal(signal, compiler.pid)
            # The shell that started the linker still holds the compiler's
            # output, so the compiler must have ended before the linker is
            # stopped and the output is read to its end.
            deadline = Time.instant + 60.seconds
            until compiler.terminated? || Time.instant > deadline
              sleep 50.milliseconds
            end
            # The signal ended the compiler, not the stop below.
            compiler.terminated?.should be_true
          ensure
            if File.exists?(linker_pid_file) && (linker_pid = File.read(linker_pid_file).strip.to_i64?)
              Process.signal(Signal::KILL, linker_pid) rescue nil
            end
            compiler.terminate(graceful: false) unless compiler.terminated?
          end
          status = compiler.wait

          status.exit_signal?.should eq(signal)
          Dir.children(cache_directory).select(&.starts_with?("crystal-run-")).should be_empty
        end
      end
    end
  {% end %}
end
