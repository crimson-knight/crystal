# crystal: strict
require "./spec_helper"

{% unless (flag?(:darwin) || flag?(:linux)) && flag?(:bits64) %}
  {% skip_file %}
{% end %}

private def foreign_exception_trace(scenario : String) : String
  with_tempfile("host.o") do |object|
    language = {{ flag?(:darwin) }} ? "objective-c++" : "c++"
    libraries = {{ flag?(:darwin) }} ? "-framework Foundation -lc++" : "-lstdc++"
    capture_result_within(["c++", "-x", language, "-c", fixture_path("foreign_exception.cpp"), "-o", object]).should be_success
    result = capture_result_within([crystal, "run", fixture_path("foreign_exception.cr"),
                                    "--link-flags", "#{Process.quote(object)} #{libraries}", "--", scenario])
    result.should be_success
    result.output
  end
end

describe "Crystal::CodeGenVisitor" do
  describe "#visit" do
    it "runs nested ensures before the host catches the original exception (#119)" do
      foreign_exception_trace("nested").should eq("throw inner outer host\n")
    end

    context "at the boundary of a Crystal rescue" do
      it "catches class zero and lets a host throw escape with and without ensure" do
        foreign_exception_trace("rescue").should eq("crystal ensure host\nthrow host\n")
      end
    end

    context "when the host throws from else after a successful body" do
      it "runs only the active ensures before the host catches the original exception" do
        foreign_exception_trace("else").should eq("body else ensure host\nbody else inner outer host\nbody else host\n")
      end
    end

    context "when return or break leaves else and the ensure throws" do
      it "runs the ensure once before the host catches the original exception" do
        foreign_exception_trace("leave_else").should eq("body else ensure host\nbody else ensure host\n")
      end
    end

    context "just past the boundary of Crystal's exception class" do
      it "refuses class one through UInt64::MAX when the host handler is missing" do
        trace = foreign_exception_trace("search")
        trace.should_not contain("rescue")
        trace.should eq("1 ensure CONTINUE_UNWIND matched\n18446744073709551615 ensure CONTINUE_UNWIND matched\n")
      end
    end
  end
end
