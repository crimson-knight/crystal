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
# *limit* it is stopped and the example fails, naming the command and the
# process the spec waited for.
def capture_result_within(list_of_arguments : Array(String), *, env : Process::Env = nil, chdir : String? = nil, limit : Time::Span = 5.minutes) : Process::Result
  process = Process.new(list_of_arguments, env: env, chdir: chdir,
    input: Process::Redirect::Close, output: Process::Redirect::Pipe, error: Process::Redirect::Pipe)
  finished = Channel(Process::Result).new(1)
  spawn do
    error_text = Channel(String).new(1)
    spawn { error_text.send(process.error.gets_to_end) }
    output_text = process.output.gets_to_end
    status = process.wait
    finished.send(Process::Result.new(status, output_text, error_text.receive))
  end

  select
  when result = finished.receive
    result
  when timeout(limit)
    process.terminate(graceful: false)
    fail "`#{list_of_arguments.join(' ')}` in #{chdir || Dir.current} was still running after #{limit.total_seconds.to_i} seconds: " \
         "the spec waited for process #{process.pid} to exit"
  end
end
