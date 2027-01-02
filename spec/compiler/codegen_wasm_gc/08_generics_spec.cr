require "./spec_helper"

describe "wasm32-gc rung 08" do
  before_each { require_wasm_gc_tools }

  it "specializes a generic box for bytes and references" do
    source = <<-'CRYSTAL'
      # crystal: strict
      # Stores either a value or a reference in its own specialization.
      class LadderBox(T)
        def initialize(@content : T)
        end

        # Returns the stored item with its concrete type.
        def content : T
          @content
        end
      end

      puts LadderBox(UInt8).new(255_u8).content
      puts LadderBox(String).new("boxed").content
      CRYSTAL
    expected = "255\nboxed\n"
    run_managed_source(source).should eq(expected)
  end
end
