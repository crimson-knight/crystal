require "../../spec_helper"
require "../../support/gc_tuning_state"

{% skip_file if LibLLVM::IS_LT_170 || !(flag?(:darwin) || (flag?(:linux) && !flag?(:android))) %}

# Capture the compiler's own report without redirecting the test runner's STDOUT.
class PartitionTimingSpecCompiler < Crystal::Compiler
  getter report = IO::Memory.new

  private def puts(line : String = "") : Nil
    @report.puts(line)
  end
end

private def with_partition_report(code : String = "puts 42", &)
  with_tempfile("partition_timing.cr", "partition_timing") do |path, executable|
    File.write(path, code)
    compiler = PartitionTimingSpecCompiler.new
    compiler.release!
    compiler.progress_tracker.stats = true
    compiler.release_islands = false
    compiler.release_units = 2
    compiler.debug = Crystal::Debug::None
    if flags = ENV["CRYSTAL_SPEC_COMPILER_FLAGS"]?
      compiler.flags.concat(flags.split)
    end
    yield compiler, Crystal::Compiler::Source.new(path, code), executable
  end
end

private READ_EXPLANATION = "read times start at the split and include bitcode serialization and BLAKE3 hashing unless the build is straight-through"

private def assert_partition_report(compiler : PartitionTimingSpecCompiler) : Nil
  report = compiler.report.to_s
  report.should contain(READ_EXPLANATION)
  report.should contain("partition 0: read at ")
  report.should contain("partition 1: read at ")
  report.should_not contain("partition 2: read at ")
end

describe Crystal::Compiler do
  around_each do |example|
    with_gc_tuning_state_restored { example.run }
  end

  describe "#build" do
    it "omits the partition clock for a single release object" do
      with_partition_report do |compiler, source, executable|
        compiler.release_units = 1
        compiler.build(source, executable)
        compiler.report.to_s.should contain("Codegen (bc+obj)")
        compiler.report.to_s.should_not contain(READ_EXPLANATION)
      end
    end

    context "at the boundary" do
      it "reports partition hashing even with --no-cache" do
        with_partition_report do |compiler, source, executable|
          compiler.no_cache = true
          compiler.straight_through?.should be_false
          compiler.build(source, executable)
          assert_partition_report(compiler)
        end
      end

      it "explains the optional hash at the first two-part cached build" do
        with_partition_report do |compiler, source, executable|
          compiler.build(source, executable)
          assert_partition_report(compiler)
        end
      end
    end

    context "just past the boundary" do
      it "rejects a missing closing bracket before reporting any partition" do
        with_partition_report("[") do |compiler, source, executable|
          expect_raises(Crystal::SyntaxException, "unterminated array literal") { compiler.build(source, executable) }
          compiler.report.to_s.should be_empty
          File.exists?(executable).should be_false
        end
      end
    end
  end

  describe "#compile_configure_program" do
    it "omits the partition clock for a single object and retains the configured program" do
      with_partition_report do |compiler, source, executable|
        compiler.release_units = 1
        result = compiler.compile_configure_program(source, executable) { |program| program.color = false }
        result.program.should eq(compiler.program)
        compiler.report.to_s.should contain("Codegen (bc+obj)")
        compiler.report.to_s.should_not contain(READ_EXPLANATION)
      end
    end

    context "at the boundary" do
      it "explains the same clock for the minimum straight-through split" do
        with_partition_report do |compiler, source, executable|
          compiler.straight_through = true
          compiler.compile_configure_program(source, executable) { }
          assert_partition_report(compiler)
        end
      end
    end

    context "just past the boundary" do
      it "rejects a missing closing bracket before reporting any partition" do
        with_partition_report("[") do |compiler, source, executable|
          expect_raises(Crystal::SyntaxException, "unterminated array literal") do
            compiler.compile_configure_program(source, executable) { }
          end
          compiler.report.to_s.should be_empty
          File.exists?(executable).should be_false
        end
      end
    end
  end
end
