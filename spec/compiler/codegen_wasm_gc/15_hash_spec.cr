require "./spec_helper"

describe "wasm32-gc rung 15" do
  before_each { require_wasm_gc_tools }

  it "overwrites a value without adding a key" do
    source = <<-'CRYSTAL'
      # crystal: strict
      counts = Hash(String, UInt8).new
      puts counts.size
      counts["left"] = 0_u8
      counts["right"] = 42_u8
      puts counts.size
      puts counts["left"]
      counts["left"] = 255_u8
      puts counts.size
      puts counts["left"]
      puts counts["right"]
      puts "missing" unless counts["center"]?
      puts counts.size
      CRYSTAL
    expected = "0\n2\n0\n2\n255\n42\nmissing\n2\n"
    run_managed_source(source).should eq(expected)
  end
end
