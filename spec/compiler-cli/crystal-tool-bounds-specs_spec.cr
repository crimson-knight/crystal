require "./spec_helper"

describe "crystal tool bounds-specs" do
  describe "#run" do
    it "advertises the tool" do
      Process.capture_result(crystal, "tool", "--help").should(be_success).output.should contain("bounds-specs")
    end

    context "at the boundary" do
      it "accepts an export without a spec destination" do
        with_tempfile("export.cr", "export.json") do |source, schema|
          File.write(source, "@[Bounds(count: 1..1)]\ndef read(count : Int32)\nend")
          Process.capture_result(crystal, "tool", "bounds-specs", source, "--openapi", schema).should be_success
          File.read(schema).should contain(%("minimum": 1))
        end
      end
    end

    context "just past the boundary" do
      it "refuses a missing source" do
        result = Process.capture_result(crystal, "tool", "bounds-specs")
        result.status.success?.should be_false
        result.should(be_failure).error.should contain("expected one Crystal source file")
      end
    end
  end

  it "runs the generated cases and catches an implementation accepting the next value" do
    with_tempfile("bounded.cr", "bounded_spec.cr", "bounded.json") do |source, output, schema|
      fixture = <<-CRYSTAL
        @[Bounds(count: 1..2, returns: 2..4)]
        def double_count(count : Int32) : Int32
          raise ArgumentError.new unless 1 <= count <= 2
          count * 2
        end
        CRYSTAL
      File.write(source, fixture)
      capture_result_within([crystal, "tool", "bounds-specs", source, "-o", output, "--openapi", schema]).should be_success
      File.read(schema).should contain(%("maximum": 2))
      File.read(output).should_not contain("Time.days_in_year")

      run = [crystal, "spec", output, "--no-color"]
      capture_result_within(run).should(be_success).output.should contain("7 examples, 0 failures")

      File.write(source, fixture.gsub("count <= 2", "count <= 3"))
      capture_result_within(run).should(be_failure).output.should contain("refuses count = 3")

      File.write(source, fixture.gsub("count * 2", "count * 3"))
      capture_result_within(run).should(be_failure).output.should contain("accepts count = 2")
    end
  end

  it "refuses an empty selection, a missing destination and an existing output" do
    with_tempfile("plain.cr", "plain_spec.cr") do |source, output|
      File.write(source, "def plain\nend\n")
      args = [crystal, "tool", "bounds-specs", source]
      capture_result_within(args).should(be_failure).error.should contain("specify -o or --openapi")
      args.concat(["-o", output])
      capture_result_within(args).should(be_failure).error.should contain("no @[Bounds] methods")
      File.exists?(output).should be_false

      File.write(output, "keep")
      capture_result_within(args).should(be_failure).error.should contain("output already exists")
      File.read(output).should eq("keep")
    end
  end
end
