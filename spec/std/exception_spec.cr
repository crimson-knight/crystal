require "./spec_helper"

private class FooError < Exception
  def message
    "#{super || ""} -- bar!"
  end
end

describe "Exception" do
  {% for example in [
                      {IndexError, "Index out of bounds"},
                      {ArgumentError, "Argument error"},
                      {TypeCastError, "Type Cast error"},
                      {InvalidByteSequenceError, "Invalid byte sequence in UTF-8 string"},
                      {DivisionByZeroError, "Division by 0"},
                      {OverflowError, "Arithmetic overflow"},
                      {NilAssertionError, "Nil assertion failed"},
                    ] %}
    it "preserves the default, empty and nil messages for {{example[0]}}" do
      {{example[0]}}.new.message.should eq({{example[1]}})
      {{example[0]}}.new("").message.should eq("")
      {{example[0]}}.new(nil).message.should be_nil
      {{example[0]}}.new("custom").to_s.should eq("custom")
    end
  {% end %}

  it "interpolates a supplied item even when it is nil" do
    NotImplementedError.new(:feature).message.should eq("Not Implemented: feature")
    NotImplementedError.new(nil).message.should eq("Not Implemented: ")
  end

  it "attaches the backtrace to the same exception when raised" do
    error = ArgumentError.new("invalid")
    error.backtrace?.should be_nil
    caught = expect_raises(ArgumentError, "invalid") { raise error }
    caught.should be(error)
    caught.backtrace?.should_not be_nil
  end

  it "allows subclassing #message" do
    ex = FooError.new("foo?")
    ex.message.should eq("foo? -- bar!")
    ex.to_s.should eq("foo? -- bar!")
    ex.inspect_with_backtrace.should contain("foo? -- bar!")
  end

  it "inspects" do
    ex = FooError.new("foo?")
    ex.inspect.should eq("#<FooError:foo? -- bar!>")
  end

  it "inspects with cause" do
    cause = Exception.new("inner")
    ex = expect_raises(Exception, "wrapper") do
      raise cause
    rescue ex
      raise Exception.new("wrapper", cause: ex)
    end

    ex.cause.should be(cause)
    ex.inspect_with_backtrace.should contain("wrapper")
    ex.inspect_with_backtrace.should contain("Caused by")
    ex.inspect_with_backtrace.should contain("inner")
  end

  it "collect memory within ensure block", tags: %w[slow compile] do
    sample = datapath("collect_within_ensure")

    _, output, error = compile_and_run_file(sample, ["--release"])

    output.to_s.should be_empty
    error.to_s.should contain("Unhandled exception: Oh no! (Exception)")
    error.to_s.should_not contain("Invalid memory access")
    error.to_s.should_not contain("Illegal instruction")
  end
end
