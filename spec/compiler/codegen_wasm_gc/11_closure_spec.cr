require "./spec_helper"

describe "wasm32-gc rung 11" do
  before_each { require_wasm_gc_tools }

  it "shares a mutable binding between sibling closures and their caller" do
    source = <<-'CRYSTAL'
      def observe : Nil
        value = 1_u8
        advance = -> { value += 1_u8 }
        read = -> { value }
        puts advance.call
        puts read.call
        value = 4_u8
        puts advance.call
        puts value
      end
      observe
      CRYSTAL
    run_managed_source(source).should eq("2\n2\n5\n5\n")
  end

  it "retains independent counter state across calls" do
    source = <<-'CRYSTAL'
      # crystal: strict
      # Returns a closure whose state outlives this invocation.
      def make_counter(start : UInt8) : Proc(UInt8)
        value = start
        -> { value += 1_u8 }
      end

      first = make_counter(253_u8)
      second = make_counter(0_u8)
      puts first.call
      puts second.call
      puts first.call
      CRYSTAL
    expected = "254\n1\n255\n"
    run_managed_source(source).should eq(expected)
  end
end
