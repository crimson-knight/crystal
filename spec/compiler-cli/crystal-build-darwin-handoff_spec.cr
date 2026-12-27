# crystal: strict
require "./spec_helper"
require "json"

{% skip_file unless flag?(:darwin) %}

private struct HandoffDecision
  include JSON::Serializable

  getter? reused : Bool
  getter reason : String
  getter server_pid : UInt32
end

private class DarwinHandoff
  @directory : String
  @report : String
  @command : Array(String)
  @env : Hash(String, String)
  @server : UInt32? = nil
  @wait_names : Array(String) = [] of String

  def initialize(@directory : String)
    Dir.mkdir(@directory)
    @report = File.join(@directory, "decision.json")
    # Set and verify the limit in the child alone. Positional arguments
    # keep the compiler path independent of shell quoting.
    limit = %q(ulimit -S -n 256 && test "$(ulimit -S -n)" = 256 || exit 125; exec "$@")
    @command = ["/bin/sh", "-c", limit, "build", crystal, "build", "--no-debug", "--no-color",
                "--prelude=empty", "--threads", "2", "--incremental", "main.cr", "-o", "app"]
    @env = {
      "CRYSTAL_CACHE_DIR"                 => File.join(@directory, "cache"),
      "CRYSTAL_INFER_REUSE"               => "1",
      "CRYSTAL_INFER_REUSE_REPORT"        => @report,
      "CRYSTAL_INFER_SERVER_IDLE_SECONDS" => "90",
    }
  end

  def check(retype : Bool) : UInt8
    checked = 0_u8
    # Include the seed, the last previously successful edit (115),
    # the first failure (116), and the full 180 edits on each route.
    181_u8.times do |step|
      value = step.odd? ? "right" : "left"
      program = source(value, retype)
      build(program, value, retype && !step.zero?)
      checked += 1_u8 unless step.zero?
    end

    # A failed handoff must leave the last server and executable alive.
    live = @server || fail "no server after the last edit"
    failed = compile(source("left", retype) + "MissingHandoffConstant\n")
    failed.status.exit_code.should eq(1_u8)
    failed.error.should contain("Error: undefined constant MissingHandoffConstant")
    decision = HandoffDecision.from_json(File.read(@report))
    decision.reused?.should be_false
    semaphore_names(live).should eq(@wait_names)
    check_output("left")
    build(source("right", retype), "right", retype)
    checked
  ensure
    if pid = @server
      if working_directory_of_process(pid.to_i64) == File.realpath(@directory)
        Process.signal(Signal::TERM, pid.to_i64)
      end
    end
  end

  private def source(value : String, retype : Bool) : String
    declaration = if retype
                    "class Sample\n  def self.value : String\n    \"#{value}\"\n  end\nend\nanswer = Sample.value"
                  else
                    "class Sample\nend\nanswer = \"#{value}\""
                  end
    <<-CRYSTAL
      lib LibC
        fun puts(str : UInt8*) : Int32
      end
      #{declaration}
      LibC.puts(pointerof(answer.@c))

      CRYSTAL
  end

  private def compile(program : String) : Process::Result
    File.write(File.join(@directory, "main.cr"), program)
    File.delete?(@report)
    capture_result_within(@command, env: @env, chdir: @directory)
  end

  private def build(program : String, expected : String, reused : Bool) : Nil
    result = compile(program)
    result.status.success?.should(be_true, result.error)
    result.error.should be_empty
    decision = HandoffDecision.from_json(File.read(@report))
    pid = decision.server_pid
    pid.positive?.should be_true
    pid.should_not eq(@server)
    seeded = !@server.nil?
    @server = pid
    decision.reused?.should eq(reused)
    (decision.reason == "the server holds no typed program yet").should eq(!seeded)
    names = semaphore_names(pid)
    if reused
      names.should eq(@wait_names)
    else
      shared = names & @wait_names
      shared.should(be_empty, "Fresh image inherited wait handles #{shared} from the previous server")
    end
    @wait_names = names
    check_output(expected)
  end

  private def semaphore_names(pid : UInt32) : Array(String)
    listing = capture_result_within(["/usr/sbin/lsof", "-nP", "-a", "-p", pid.to_s, "-Fftn"])
    listing.status.success?.should(be_true, listing.error)
    rows = listing.output.lines
    rows.first.should eq("p#{pid}")
    names = rows.select(&.starts_with?("n/CRYSTAL/"))
    names.size.should eq(rows.count("tPSXSEM"))

    # The main thread opens its own handle and the monitor's. When a
    # syscall blocks, the monitor can open a third for a pool thread.
    # Retain duplicate creator names so a leaked handle cannot disappear.
    names.size.should be >= 2_u8
    names.size.should(be <= 3_u8, "Too many wait handles in server #{pid}: #{names}")
    names.uniq.size.should eq(names.size == 2_u8 ? 1_u8 : 2_u8)
    names.sort
  end

  private def check_output(value : String) : Nil
    output = capture_result_within([File.join(@directory, "app")])
    output.status.exit_code.should eq(0_u8)
    output.error.should be_empty
    output.output.should eq("#{value}\n")
  end
end

describe "Darwin compiler handoff" do
  {false, true}.each do |retype|
    it "keeps the server bounded and recovers after 180 edits with reuse=#{retype}" do
      with_tempfile("semaphore-#{retype}") do |directory|
        DarwinHandoff.new(directory).check(retype).should eq(180_u8)
      end
    end
  end
end
