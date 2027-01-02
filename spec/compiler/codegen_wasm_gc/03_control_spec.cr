require "./spec_helper"

describe "wasm32-gc rung 03" do
  before_each { require_wasm_gc_tools }

  it "evaluates recursion inside a loop at zero and five" do
    source = <<-'CRYSTAL'
      # crystal: strict
      # Returns the factorial for the small inputs below.
      def factorial(value : UInt8) : UInt8
        if value == 0_u8
          1_u8
        else
          value * factorial(value - 1_u8)
        end
      end

      index = 0_u8
      while index <= 5_u8
        puts factorial(index)
        index += 1_u8
      end
      CRYSTAL
    expected = "1\n1\n2\n6\n24\n120\n"
    run_managed_source(source).should eq(expected)
  end
end
