require "./spec_helper"

describe "wasm32-gc rung 07" do
  before_each { require_wasm_gc_tools }

  it "preserves signed payloads in a mixed union" do
    source = <<-'CRYSTAL'
      # crystal: strict
      # Narrows a mixed value, keeping a negative payload intact.
      def display(value : Int32 | String | Nil) : Nil
        if value.is_a?(Int32)
          puts value + 1
        elsif value.is_a?(String)
          puts value
        else
          puts "missing"
        end
      end

      display(-42)
      display("text")
      display(nil)
      CRYSTAL
    expected = "-41\ntext\nmissing\n"
    run_managed_source(source).should eq(expected)
  end
end
