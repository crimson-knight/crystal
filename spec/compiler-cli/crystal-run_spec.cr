require "./spec_helper"

describe "`crystal eval`" do
  it "forwards spec options and inherits the JUnit environment" do
    with_tempdir "junit-eval" do
      source = %(require "spec"\nit("evaluated") { 1.should eq(1) })
      run = capture_result_within([crystal, "eval", source, "--", "--tap", "--junit_output=eval.xml"],
        env: {"CRYSTAL_SPEC_FLAGS" => "inherited"})
      run.should be_success
      run.output.should eq("ok 1 - evaluated\n1..1\n")
      report = File.read("eval.xml")
      report.should contain(%(name="flags" value="inherited"))
      report.should contain(%(name="evaluated" line="2"))
    end
  end
end

describe "`crystal run`" do
  it "shows usage with --help" do
    Process.capture_result(crystal, "run", "--help")
      .should(be_success)
      .output.should(contain("Usage: crystal run"))
  end

  it "runs hello world with empty prelude" do
    Process.capture_result(crystal, "run", "--prelude=empty", fixture_path("empty-hello-world.cr"))
      .should(be_success)
      .output.should(eq("hello world\n"))
  end

  it "passes arguments to the target program after --" do
    Process.capture_result(crystal, "run", fixture_path("empty-echo.cr"), "--prelude=empty", "--", "foo", "bar", "--help")
      .should(be_success)
      .output.should(eq("foo\nbar\n--help\n"))
  end

  it "exits with process exit status" do
    Process.capture_result(crystal, "run", "--prelude=empty", fixture_path("empty-exit42.cr"))
      .should(be_failure(42))
  end
end
