# crystal: strict
require "./spec_helper"
require "../support/darwin_descriptor_snapshot"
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
  @wait_handles = [] of DarwinDescriptorSnapshot::Handle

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
    semaphore_handles(live).should eq(@wait_handles)
    check_output("left")
    build(source("right", retype), "right", retype)
    checked
  ensure
    if pid = @server
      if DarwinDescriptorSnapshot.owns_directory?(pid, @directory)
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
    handles = semaphore_handles(pid)
    if reused
      handles.should eq(@wait_handles)
    else
      shared = handles.map(&.name) & @wait_handles.map(&.name)
      shared.should(be_empty, "Fresh image inherited wait handles #{shared} from the previous server")
    end
    @wait_handles = handles
    check_output(expected)
  end

  private def semaphore_handles(pid : UInt32) : Array(DarwinDescriptorSnapshot::Handle)
    DarwinDescriptorSnapshot.owns_directory?(pid, @directory).should(be_true,
      "Cannot confirm the working directory of the reported server #{pid}")
    DarwinDescriptorSnapshot.wait_handles(pid)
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
