require "./spec_helper"

describe "wasm32-gc rung 02" do
  before_each { require_wasm_gc_tools }

  it "handles the signed minimum, unsigned maximum and first overflow outside the byte range" do
    source = <<-'CRYSTAL'
      puts -2147483648
      puts 4294967295_u32
      puts 254_u8 + 1_u8
      begin
        puts 255_u8 + 1_u8
      rescue OverflowError
        puts "too high"
      end
      begin
        puts 0_u8 - 1_u8
      rescue OverflowError
        puts "too low"
      end
      CRYSTAL
    expected = "-2147483648\n4294967295\n255\ntoo high\ntoo low\n"
    run_managed_source(source).should eq(expected)
    run_managed_source(source, release: true).should eq(expected)
  end

  it "keeps checked arithmetic in a release module" do
    run_managed_source("puts 20 + 22", release: true).should eq("42\n")
  end

  it "checks signed overflow after the last valid addition" do
    source = <<-'CRYSTAL'
      # crystal: strict
      # Keeps the checked addition on the runtime path.
      def successor(value : Int32) : Int32
        value + 1
      end

      puts successor(-2)
      puts 7.0_f64 / 2.0_f64
      puts successor(2_147_483_646)
      begin
        puts successor(2_147_483_647)
      rescue OverflowError
        puts "overflow"
      end
      CRYSTAL
    expected = "-1\n3.5\n2147483647\noverflow\n"
    run_managed_source(source).should eq(expected)
    run_managed_source(source, release: true).should eq(expected)
  end
end
