require "./spec_helper"

describe "wasm32-gc rung 04" do
  before_each { require_wasm_gc_tools }

  it "shares mutated fields across object aliases" do
    source = <<-'CRYSTAL'
      # crystal: strict
      # Holds a byte shared by two references.
      class Counter
        def initialize(@value : UInt8)
        end

        # Reads the current count.
        def value : UInt8
          @value
        end

        # Advances the count by one.
        def advance : Nil
          @value += 1_u8
        end
      end

      counter = Counter.new(254_u8)
      other = counter
      puts other.value
      counter.advance
      puts other.value
      puts Counter.new(0_u8).value
      CRYSTAL
    expected = "254\n255\n0\n"
    run_managed_source(source).should eq(expected)
  end
end
