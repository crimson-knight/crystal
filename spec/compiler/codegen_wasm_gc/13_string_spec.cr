require "./spec_helper"

describe "wasm32-gc rung 13" do
  before_each { require_wasm_gc_tools }

  it "builds UTF-8 and reads its last byte and missing index" do
    source = <<-'CRYSTAL'
      # crystal: strict
      text = String.build do |builder|
        builder << "A"
        builder << "é"
      end
      puts text
      puts text.bytesize
      puts text.byte_at(0_u8)
      puts text.byte_at(1_u8)
      puts text.byte_at(2_u8)
      puts "missing" unless text.byte_at?(3_u8)
      CRYSTAL
    expected = "Aé\n3\n65\n195\n169\nmissing\n"
    run_managed_source(source).should eq(expected)
  end
end
