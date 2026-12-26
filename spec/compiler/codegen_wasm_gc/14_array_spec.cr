require "./spec_helper"

describe "wasm32-gc rung 14" do
  before_each { require_wasm_gc_tools }

  it "preserves the saved slot across growth and a bounds error" do
    source = <<-'CRYSTAL'
      # crystal: strict
      list_of_bytes = Array(UInt8).new(2_u8)
      puts list_of_bytes.size
      list_of_bytes << 0_u8
      list_of_bytes << 42_u8
      saved_index = 1_u8
      puts list_of_bytes.size
      puts list_of_bytes[saved_index]
      # The third insertion crosses the initial capacity.
      list_of_bytes << 255_u8
      puts list_of_bytes.size
      puts list_of_bytes[0_u8]
      puts list_of_bytes[saved_index]
      puts list_of_bytes[2_u8]
      begin
        puts list_of_bytes[3_u8]
      rescue IndexError
        puts "bounds"
      end
      puts "missing" unless list_of_bytes[3_u8]?
      puts list_of_bytes.size
      CRYSTAL
    expected = "0\n2\n42\n3\n0\n42\n255\nbounds\nmissing\n3\n"
    run_managed_source(source).should eq(expected)
  end
end
