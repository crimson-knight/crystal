require "./spec_helper"

private def run_boundary_specs(fixture : String, examples : Int32) : String
  with_tempfile("edges.cr", "edges_spec.cr") do |source, output|
    File.write(source, fixture)
    capture_result_within([crystal, "tool", "bounds-specs", source, "-o", output]).should be_success
    run = capture_result_within([crystal, "spec", output, "--no-color", "--verbose"])
    run.should(be_success).output.should contain("#{examples} examples, 0 failures, 0 errors, 0 pending")
    run.output
  end
end

describe "crystal tool bounds-specs" do
  describe "#run" do
    it "advertises the tool" do
      Process.capture_result(crystal, "tool", "--help").should(be_success).output.should contain("bounds-specs")
    end

    it "explains the two output choices" do
      help = Process.capture_result(crystal, "tool", "bounds-specs", "--help").should(be_success).output
      help.should contain("FILE [-o FILE_spec.cr] [--openapi FILE.json]")
      help.should contain("Specify at least one of -o or --openapi")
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
      it "refuses two sources before writing either output" do
        with_tempfile("one.cr", "two.cr", "two_spec.cr", "two.json") do |first, second, output, schema|
          File.write(first, "@[Bounds(x: 1..1)]\ndef one(x : Int32)\nend")
          File.write(second, "@[Bounds(x: 1..1)]\ndef two(x : Int32)\nend")
          result = capture_result_within([crystal, "tool", "bounds-specs", first, second, "-o", output, "--openapi", schema])
          result.should(be_failure(1)).error.should eq("Error: expected one Crystal source file\n")
          File.exists?(output).should be_false
          File.exists?(schema).should be_false
        end
      end

      it "refuses two paths that expand to the same destination before writing" do
        with_tempfile("same.cr", "same_spec.cr") do |source, output|
          File.write(source, "@[Bounds(x: 1..1)]\ndef same(x : Int32)\nend")
          equivalent = "#{File.dirname(output)}/./#{File.basename(output)}"
          result = capture_result_within([crystal, "tool", "bounds-specs", source, "-o", output, "--openapi", equivalent])
          result.should(be_failure(1)).error.should eq("Error: choose distinct outputs\n")
          File.exists?(output).should be_false
        end
      end

      it "refuses a missing source" do
        result = Process.capture_result(crystal, "tool", "bounds-specs")
        result.status.success?.should be_false
        result.should(be_failure).error.should contain("expected one Crystal source file")
      end
    end
  end

  it "executes both Int128 extremes, an Int128 enum nonmember and UInt64::MAX" do
    run = run_boundary_specs(<<-CRYSTAL, 15)
      @[Bounds(number: #{Int128::MIN}_i128..#{Int128::MAX}_i128, returns: #{Int128::MIN}_i128..#{Int128::MAX}_i128)]
      def wide(number : Int128) : Int128
        number
      end

      @[Bounds(choice: [1])]
      def select_one(choice : Int128)
        raise ArgumentError.new unless choice == 1
      end

      @[Bounds(limit: #{UInt64::MAX}_u64..#{UInt64::MAX}_u64)]
      def maximum(limit : UInt64)
        raise ArgumentError.new unless limit == UInt64::MAX
      end
      CRYSTAL
    run.should contain("accepts number = #{Int128::MIN}_i128")
    run.should contain("accepts number = #{Int128::MAX}_i128")
    run.should contain("refuses choice = #{Int128::MIN}_i128")
    run.should contain("accepts limit = #{UInt64::MAX}_u64")
    run.should contain("refuses limit = #{UInt64::MAX - 1}_u64")
  end

  it "executes calls and compiler probes with quoted external names" do
    run = run_boundary_specs(<<-'CRYSTAL', 12)
      @[Bounds(count: 1..1, size: 2..2)]
      def read_items("item-count" count : Int32, "item\"size" size : Int32)
        raise ArgumentError.new unless count == 1 && size == 2
      end
      CRYSTAL
    run.should contain("refuses missing count")
    run.should contain("refuses the wrong type for size")
  end

  it "checks only the result when a String parameter is named returns" do
    run = run_boundary_specs(<<-CRYSTAL, 1)
      @[Bounds(returns: 1..3)]
      def measured_size(returns : String) : Int32
        returns.size
      end
      CRYSTAL
    run.should contain("checks the return value")
    run.should_not contain("refuses")
  end

  it "accepts only nil for a required Nil parameter" do
    run = run_boundary_specs(<<-CRYSTAL, 3)
      @[Bounds(value: :nilable)]
      def only_nil(value : Nil)
      end
      CRYSTAL
    run.should contain("accepts value = nil")
    run.should contain("refuses the wrong type for value")
    run.should contain("refuses missing value")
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
