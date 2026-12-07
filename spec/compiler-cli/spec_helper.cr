require "spec"
require "./support/expectations"
require "../support/tempfile"

CRYSTAL_BIN = ENV.fetch("CRYSTAL_SPEC_COMPILER_BIN") { Path[Dir.current, ".build", "crystal"].to_s }

def crystal
  CRYSTAL_BIN
end

def fixture_path(name : String)
  File.expand_path(File.join(__DIR__, "fixtures", name))
end

# Runs a command line of a CLI spec and returns its result, as
# `Process.capture_result` does. When the process is still running after
# *limit* it is stopped, together with every process that has the same
# command line and works in *chdir* (a build server and its build process,
# which leave the client's session), and the example fails with the command,
# the process the spec waited for and what the process had printed.
#
# The slowest single build of these specs took about 10 seconds on a shared
# runner, so the limit is about ten times that. `CRYSTAL_SPEC_PROCESS_TIMES=1`
# prints how long each process took.
def capture_result_within(list_of_arguments : Array(String), *, env : Process::Env = nil, chdir : String? = nil, limit : Time::Span = 90.seconds) : Process::Result
  started_at = Time.instant
  process = Process.new(list_of_arguments, env: env, chdir: chdir,
    input: Process::Redirect::Close, output: Process::Redirect::Pipe, error: Process::Redirect::Pipe)
  output_text = IO::Memory.new
  error_text = IO::Memory.new
  finished = Channel(Process::Status).new(1)
  spawn do
    errors_read = Channel(Nil).new(1)
    spawn do
      IO.copy(process.error, error_text)
      errors_read.send(nil)
    end
    IO.copy(process.output, output_text)
    errors_read.receive
    finished.send(process.wait)
  end

  select
  when status = finished.receive
    if ENV["CRYSTAL_SPEC_PROCESS_TIMES"]? == "1"
      STDERR.puts "#{(Time.instant - started_at).total_seconds.round(1)} s: #{list_of_arguments.join(' ')}"
    end
    Process::Result.new(status, output_text.to_s, error_text.to_s)
  when timeout(limit)
    process.terminate(graceful: false)
    list_of_stopped_process_ids = stop_processes_working_in(chdir, list_of_arguments, except: process.pid) if chdir
    fail "`#{list_of_arguments.join(' ')}` in #{chdir || Dir.current} was still running after #{limit.total_seconds.to_i} seconds: " \
         "the spec waited for process #{process.pid} to exit, and also stopped #{list_of_stopped_process_ids.try(&.join(", ")).presence || "no other process"}.\n" \
         "It had printed:\n#{output_text}\n#{error_text}"
  end
end

# Stops every process, and its process group, whose command line ends with
# *list_of_arguments* (after the program name) and whose working directory is
# *directory*, and returns their ids.
def stop_processes_working_in(directory : String, list_of_arguments : Array(String), *, except : Int64) : Array(Int64)
  real_directory = File.realpath(directory)
  command_tail = list_of_arguments[1..].join(' ')
  list_of_process_ids = [] of Int64
  Process.capture_result(["ps", "-axo", "pid=,command="]).output.each_line do |line|
    fields = line.strip.split(' ', 2)
    next unless fields.size == 2 && fields[1].ends_with?(command_tail)
    pid = fields[0].to_i64?
    next unless pid && pid != except
    next unless working_directory_of_process(pid) == real_directory

    list_of_process_ids << pid
  end

  list_of_process_ids.each do |pid|
    # The build server leads a session and group of its own.
    Process.signal(Signal::KILL, -pid) rescue nil
    Process.signal(Signal::KILL, pid) rescue nil
  end
  list_of_process_ids
end

# The working directory of process *pid*, or `nil` when it cannot be read.
def working_directory_of_process(pid : Int64) : String?
  {% if flag?(:linux) %}
    File.realpath("/proc/#{pid}/cwd")
  {% else %}
    lsof = Process.find_executable("lsof")
    return unless lsof

    name_line = Process.capture_result([lsof, "-a", "-p", pid.to_s, "-d", "cwd", "-Fn"]).output.each_line.find(&.starts_with?('n'))
    name_line.try { |line| File.realpath(line.lchop('n')) }
  {% end %}
rescue File::Error | IO::Error
  nil
end
