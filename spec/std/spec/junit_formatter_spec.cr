require "../spec_helper"
require "xml"
require "./junit_schema"

class Spec::JUnitFormatter
  property started_at
end

private class MyException < Exception
end

describe "JUnit Formatter" do
  it "validates the actual file for a mixed run with per-example properties" do
    with_tempfile "mixed.xml" do |path|
      console = IO::Memory.new
      cli = Spec::CLI.new(console)
      cli.add_formatter(Spec::JUnitFormatter.file(cli, Path.new(path)))
      root = cli.root_context
      root.describe("outer", "a.cr", 1, 6, false, "group") do
        root.it("passes", "a.cr", 2, 2, false, "local") do
          current = Fiber.current.junit_details
          current.try(&.properties["proof"]?).should be_nil
          Spec.report_property("proof", "first")
          current.try(&.properties["proof"]?).should eq("first")
          Spec.report_property("proof", "one\t&\ntwo")
        end
        root.it("compares", "a.cr", 3, 3, false, nil) { 1.should eq(2) }
        root.it("raises", "b.cr", 4, 4, false, nil) do
          Fiber.current.junit_details.try(&.properties["proof"]?).should be_nil
          raise "red \e[31mtext"
        end
        root.it("waits", "b.cr", 5, 5, false, nil) do
          Fiber.current.junit_details.try(&.recording?).should be_true
          pending! "later"
        end
      end
      root.run
      root.finish(1.second)
      console.to_s.should contain("4 examples, 1 failures, 1 errors, 1 pending")
      report = File.read(path)
      check_junit_schema(report)
      xml = XML.parse(report)
      xml.xpath_nodes("//testcase").size.should eq(4)
      xml.xpath_nodes("//property[@name='proof']").size.should eq(1)
      xml.xpath_string("string(//testcase[@line='2']/properties/property[@name='proof']/@value)").should eq("one\t&\ntwo")
      xml.xpath_string("string(//testcase[@line='3']/failure/@message)").should eq("Expected: 2\n     got: 1")
      xml.xpath_string("string(//testcase[@line='4']/error/@message)").should eq("red �[31mtext")
      xml.xpath_string("string(//testcase[@line='5']/skipped/@message)").should eq("later")
    end
  end

  it "reports successful results with complete identities" do
    report = build_report do |f|
      f.report Spec::Result.new(:success, "should do something", "spec/some_spec.cr", 33, nil, nil)
      f.report Spec::Result.new(:success, "should do something else", "spec/some_spec.cr", 50, nil, nil)
    end
    check_junit_schema(report)
    xml = XML.parse(report)
    xml.xpath_string("string(/testsuites/testsuite/@hostname)").should eq(System.hostname)
    xml.xpath_string("string(//testsuite/@tests)").should eq("2")
    xml.xpath_nodes("//testcase").map { |t| {t["file"], t["classname"], t["name"], t["line"], t["time"]} }.should eq([
      {"spec/some_spec.cr", "spec.some_spec", "should do something", "33", "0.0"},
      {"spec/some_spec.cr", "spec.some_spec", "should do something else", "50", "0.0"},
    ])
    xml.xpath_nodes("//testcase/*").size.should eq(0)
  end

  it "reports skipped examples even without an explicit reason" do
    report = build_report { |f| f.report Spec::Result.new(:pending, "todo", "spec/a.cr", 1, nil, nil) }
    xml = XML.parse(report)
    xml.xpath_string("string(//testsuite/@skipped)").should eq("1")
    xml.xpath_string("string(//testcase/skipped/@message)").should eq("Pending")
  end

  it "reports failures with a type even without an exception" do
    report = build_report { |f| f.report Spec::Result.new(:fail, "fails", "spec/a.cr", 1, nil, nil) }
    xml = XML.parse(report)
    xml.xpath_string("string(//testsuite/@failures)").should eq("1")
    xml.xpath_string("string(//testcase/failure/@type)").should eq("failure")
  end

  it "reports errors with their original type and message" do
    report = build_report { |f| f.report Spec::Result.new(:error, "raises", "spec/a.cr", 1, nil, MyException.new("foo")) }
    xml = XML.parse(report)
    xml.xpath_string("string(//testsuite/@errors)").should eq("1")
    xml.xpath_string("string(//testcase/error/@type)").should eq("MyException")
    xml.xpath_string("string(//testcase/error/@message)").should eq("foo")
  end

  it "totals agree with the examples after each result in every order" do
    rows = [
      Spec::Result.new(:success, "pass", "a.cr", 1, 2.seconds, nil),
      Spec::Result.new(:fail, "fail", "b.cr", 2, 0.5.seconds, nil),
      Spec::Result.new(:error, "error", "a.cr", 3, nil, nil),
      Spec::Result.new(:pending, "skip", "b.cr", 4, nil, nil),
    ]
    (0..4).each do |size|
      rows.each_permutation(size) do |prefix|
        report = build_report { |f| prefix.each { |row| f.report(row) } }
        xml = XML.parse(report)
        xml.xpath_string("string(/testsuites/@tests)").should eq(size.to_s)
        xml.xpath_nodes("//testsuite").map(&.["name"]).should eq(prefix.map(&.file).uniq)
        xml.xpath_nodes("/testsuites | //testsuite").each do |suite|
          expected = prefix.select { |r| suite.name == "testsuites" || r.file == suite["name"] }
          suite.xpath_nodes(".//testcase").map(&.["name"]).sort.should eq(expected.map(&.description).sort)
          suite["tests"].should eq(expected.size.to_s)
          {"failures" => "fail", "errors" => "error", "skipped" => "skip"}.each do |key, label|
            suite[key].should eq(expected.count { |r| r.description == label }.to_s)
          end
          if suite.name == "testsuite"
            times = {"pass" => 2.0, "fail" => 0.5, "error" => 0.0, "skip" => 0.0}
            suite["time"].to_f.should eq(expected.sum { |r| times[r.description] })
          end
        end
      end
    end
    check_junit_schema(build_report { |f| rows.each { |row| f.report(row) } })
  end

  it "preserves exactly the XML 1.0 characters in every text position" do
    controls = (0..31).map(&.chr).join
    legal = %(&<>"' \u007F\u0085\uD7FF\uE000\uFFFD\u{10000}\u{10FFFF})
    raw = controls + legal + "\uFFFE\uFFFF\xFF"
    expected = "�" * 9 + "\t\n��\r" + "�" * 18 + legal + "���"
    report = build_report do |f|
      f.report Spec::Result.new(:error, raw, "spec/#{raw}.cr", 1, nil, MyException.new(raw))
    end
    check_junit_schema(report)
    xml = XML.parse(report)
    xml.xpath_string("string(//testcase/@file)").should eq("spec/#{expected}.cr")
    xml.xpath_string("string(//testcase/@name)").should eq(expected)
    xml.xpath_string("string(//error/@message)").should eq(expected)
  end

  it "encodes class names from the relative file path" do
    output = build_report do |f|
      f.report Spec::Result.new(:success, "foo", __FILE__, __LINE__, nil, nil)
    end

    classname = XML.parse(output).xpath_string("string(//testsuite/testcase[1]/@classname)")
    classname.should eq("spec.std.spec.junit_formatter_spec")
  end

  it "outputs timestamp according to RFC 3339" do
    now = Time.utc

    output = build_report(timestamp: now) do |f|
      f.report Spec::Result.new(:success, "foo", __FILE__, __LINE__, nil, nil)
    end

    classname = XML.parse(output).xpath_string("string(//testsuite[1]/@timestamp)")
    classname.should eq(now.to_rfc3339)
  end

  it "escapes spec names" do
    output = build_report do |f|
      f.report Spec::Result.new(:success, %(complicated " <n>'&ame), __FILE__, __LINE__, nil, nil)
      f.report Spec::Result.new(:success, %(ctrl characters follow - \r\n), __FILE__, __LINE__, nil, nil)
    end

    name = XML.parse(output).xpath_string("string(//testsuite/testcase[1]/@name)")
    name.should eq(%(complicated " <n>'&ame))

    name = XML.parse(output).xpath_string("string(//testsuite/testcase[2]/@name)")
    name.should eq(%(ctrl characters follow - \r\n))
  end

  it "report failure stacktrace if present" do
    cause = exception_with_backtrace("Something happened")

    output = build_report do |f|
      f.report Spec::Result.new(:fail, "foo", __FILE__, __LINE__, nil, cause)
    end

    xml = XML.parse(output)
    name = xml.xpath_string("string(//testsuite/testcase[1]/failure/@message)")
    name.should eq("Something happened")

    backtrace = xml.xpath_string("string(//testsuite/testcase[1]/failure/text())")
    backtrace.should eq(cause.backtrace.join('\n'))
  end

  it "report error stacktrace if present" do
    cause = exception_with_backtrace("Something happened")

    output = build_report do |f|
      f.report Spec::Result.new(:error, "foo", __FILE__, __LINE__, nil, cause)
    end

    xml = XML.parse(output)
    name = xml.xpath_string("string(//testsuite/testcase[1]/error/@message)")
    name.should eq("Something happened")

    backtrace = xml.xpath_string("string(//testsuite/testcase[1]/error/text())")
    backtrace.should eq(cause.backtrace.join('\n'))
  end
end

private def build_report(timestamp = nil, &)
  output = String::Builder.new
  cli = Spec::CLI.new
  formatter = Spec::JUnitFormatter.new(cli, output)
  formatter.started_at = timestamp if timestamp
  yield formatter
  formatter.finish(Time::Span.zero, false)
  output.to_s.chomp
end

private def exception_with_backtrace(msg)
  raise Exception.new(msg)
rescue e
  e
end

describe Spec do
  describe ".report_property" do
    it "leaves ordinary examples usable with other formatters" do
      Spec.report_property("story", "paid").should be_nil
    end

    context "at the boundary" do
      it "accepts a one-character key and an empty value" do
        Spec.report_property("a", "").should be_nil
      end
    end

    context "just past the boundary" do
      it "refuses an empty name" do
        expect_raises(ArgumentError, "A report property needs a name") { Spec.report_property("", "x") }
      end
    end
  end
end

private class RefusingReport < IO::Memory
  def close : Nil
    super
    raise IO::Error.new("No space left on device")
  end
end

describe Spec::JUnitFormatter do
  describe "#finish" do
    it "writes a valid empty report" do
      report = build_report { }
      check_junit_schema(report)
      XML.parse(report).xpath_string("string(/testsuites/@tests)").should eq("0")
    end

    context "at the boundary" do
      it "closes the stream after the final result" do
        output = IO::Memory.new
        formatter = Spec::JUnitFormatter.new(Spec::CLI.new, output)
        output.closed?.should be_false
        formatter.report Spec::Result.new(:success, "ok", "a.cr", 1, nil, nil)
        output.closed?.should be_false
        formatter.finish(Time::Span.zero, false)
        output.closed?.should be_true
      end
    end

    context "just past the boundary" do
      it "reports a failure flushing the last bytes" do
        formatter = Spec::JUnitFormatter.new(Spec::CLI.new, RefusingReport.new)
        expect_raises(Spec::JUnitFormatter::WriteError, "Cannot write JUnit report 'output': No space left on device") do
          formatter.finish(Time::Span.zero, false)
        end
      end
    end
  end
end

describe Spec::ObjectExtensions do
  describe "#should" do
    it "preserves structured equality values even with a custom message" do
      xml = failed_comparison { 0.should eq(1), "different" }
      xml.xpath_string("string(//failure/@message)").should eq("different")
      xml.xpath_string("string(//property[@name='expected']/@value)").should eq("1")
      xml.xpath_string("string(//property[@name='actual']/@value)").should eq("0")
    end

    context "at the boundary" do
      it "returns the matching empty string" do
        "".should(eq("")).should be_empty
      end
    end

    context "just past the boundary" do
      it "keeps the original failure outside a report" do
        expect_raises(Spec::AssertionFailed, "different") { "".should eq("a"), "different" }
      end
    end
  end

  describe "#should_not" do
    it "keeps both equal values on a negative assertion" do
      xml = failed_comparison { 0.should_not eq(0) }
      xml.xpath_string("string(//property[@name='expected']/@value)").should eq("0")
      xml.xpath_string("string(//property[@name='actual']/@value)").should eq("0")
    end

    context "at the boundary" do
      it "returns the first different value" do
        1.should_not(eq(0)).should eq(1)
      end
    end

    context "just past the boundary" do
      it "rejects equal values" do
        expect_raises(Spec::AssertionFailed, "equal") { 0.should_not eq(0), "equal" }
      end
    end
  end
end

private def failed_comparison(&block : ->) : XML::Document
  output = String::Builder.new
  cli = Spec::CLI.new(IO::Memory.new)
  formatter = Spec::JUnitFormatter.new(cli, output)
  cli.add_formatter(formatter)
  before = Fiber.current.junit_details
  cli.root_context.it("comparison", "price.cr", 1, 1, false, nil, &block)
  cli.root_context.run
  Fiber.current.junit_details.should eq(before)
  formatter.finish(Time::Span.zero, false)
  XML.parse(output.to_s)
end

describe IO::FileDescriptor do
  describe "#write" do
    it "leaves writes to other descriptors alone" do
      with_tempfile "write" do |path|
        File.open(path, "w") { |io| io.write("text".to_slice) }
        File.read(path).should eq("text")
      end
    end

    context "at the boundary" do
      it "passes through an empty slice" do
        with_tempfile "empty" do |path|
          File.open(path, "w") { |io| io.write("".to_slice) }
          File.read(path).should be_empty
        end
      end
    end

    context "just past the boundary" do
      it "preserves the refusal after close" do
        with_tempfile "closed" do |path|
          io = File.new(path, "w")
          io.close
          expect_raises(IO::Error, "Closed stream") { io.write("x".to_slice) }
        end
      end
    end
  end

  describe "#write_byte" do
    it "passes through a byte exactly once" do
      with_tempfile "byte" do |path|
        File.open(path, "w") { |io| io.write_byte(65_u8) }
        File.read(path).should eq("A")
      end
    end

    context "at the boundary" do
      it "passes both byte limits" do
        with_tempfile "byte-limits" do |path|
          File.open(path, "w") do |io|
            io.write_byte(0_u8)
            io.write_byte(255_u8)
          end
          File.read(path).should eq("\x00\xFF")
        end
      end
    end

    context "just past the boundary" do
      it "preserves the refusal after close" do
        with_tempfile "closed-byte" do |path|
          io = File.new(path, "w")
          io.close
          expect_raises(IO::Error, "Closed stream") { io.write_byte(0_u8) }
        end
      end
    end
  end
end
