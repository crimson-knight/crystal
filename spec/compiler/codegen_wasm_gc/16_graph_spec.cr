require "./spec_helper"

describe "wasm32-gc rung 16" do
  before_each { require_wasm_gc_tools }

  it "keeps two live objects across four million allocations" do
    source = <<-'CRYSTAL'
      # crystal: strict
      # Keeps the preceding link alive while the head is reachable.
      class GraphLink
        def initialize(@value : UInt8, @previous : GraphLink?)
        end

        # Reads the position in this chain.
        def value : UInt8
          @value
        end

        # Returns the older link, or nil at the tail.
        def previous : GraphLink?
          @previous
        end
      end

      # Allocates 128 links and walks all of them before releasing the chain.
      def chain_sum : UInt32
        head = nil
        index = 0_u8
        while index < 128_u8
          head = GraphLink.new(index, head)
          index += 1_u8
        end
        sum = 0_u32
        while link = head
          sum += link.value.to_u32
          head = link.previous
        end
        sum
      end

      retained = GraphLink.new(255_u8, GraphLink.new(0_u8, nil))
      puts retained.value
      total = 0_u32
      round = 0_u16
      while round < 32_768_u16
        total += chain_sum
        round += 1_u16
      end
      puts total
      if tail = retained.previous
        puts tail.value
      end
      CRYSTAL
    expected = "255\n266338304\n0\n"
    run_managed_source(source).should eq(expected)
  end
end
