require "./spec_helper"

describe "wasm32-gc floating-point output" do
  before_each { require_wasm_gc_tools }

  it "stops at the shortest decimal for 1.1 and other fractions" do
    source = <<-'CRYSTAL'
      puts 1.1
      puts 0.3
      puts 2.5
      puts 100.0
      puts -0.5
      CRYSTAL
    run_managed_source(source).should eq("1.1\n0.3\n2.5\n100.0\n-0.5\n")
  end

  it "prints large integers, signed zero and decimal fractions" do
    source = <<-'CRYSTAL'
      puts 1.5e10
      puts 0.0
      puts -0.0
      puts 0.1
      puts 0.2
      puts 123.456
      puts 3.14159
      CRYSTAL
    expected = "15000000000.0\n0.0\n-0.0\n0.1\n0.2\n123.456\n3.14159\n"
    run_managed_source(source).should eq(expected)
    run_managed_source(source, release: true).should eq(expected)
  end

  it "prints the binary64 range and all 17 significant digits" do
    source = <<-'CRYSTAL'
      puts 5.0e-324
      puts 2.225073858507201e-308
      puts 2.2250738585072014e-308
      puts 1.7976931348623157e308
      puts -1.7976931348623157e308
      puts 1.0
      puts -1.25
      puts 0.1 + 0.2
      puts 1.0000000000000002
      CRYSTAL
    expected = "5.0e-324\n2.225073858507201e-308\n2.2250738585072014e-308\n1.7976931348623157e+308\n-1.7976931348623157e+308\n1.0\n-1.25\n0.30000000000000004\n1.0000000000000002\n"
    run_managed_source(source).should eq(expected)
    run_managed_source(source, release: true).should eq(expected)
  end

  it "switches notation at both binary64 boundaries" do
    source = <<-'CRYSTAL'
      puts 9.999999999999999e-5
      puts 0.0001
      puts 999999999999999.9
      puts 1.0e15
      puts -1.0e-5
      CRYSTAL
    expected = "9.999999999999999e-5\n0.0001\n999999999999999.9\n1.0e+15\n-1.0e-5\n"
    run_managed_source(source).should eq(expected)
  end

  it "prints the binary32 range and all nine significant digits" do
    source = <<-'CRYSTAL'
      puts 1.0e-45_f32
      puts 1.1754942e-38_f32
      puts 1.1754944e-38_f32
      puts 3.40282347e38_f32
      puts 1.0_f32
      puts -1.25_f32
      puts 0.1_f32 + 0.2_f32
      puts 1.00014165e-36_f32
      puts 3.0540412e5_f32
      CRYSTAL
    expected = "1.0e-45\n1.1754942e-38\n1.1754944e-38\n3.4028235e+38\n1.0\n-1.25\n0.3\n1.00014165e-36\n305404.12\n"
    run_managed_source(source).should eq(expected)
    run_managed_source(source, release: true).should eq(expected)
  end

  it "switches notation at both binary32 boundaries" do
    source = <<-'CRYSTAL'
      puts 9.999999e-5_f32
      puts 0.0001_f32
      puts 9.999999e14_f32
      puts 1.0e15_f32
      puts -1.0e-5_f32
      CRYSTAL
    expected = "9.999999e-5\n0.0001\n999999900000000.0\n1.0e+15\n-1.0e-5\n"
    run_managed_source(source).should eq(expected)
  end

  it "preserves both signs of zero and prints nonfinite values at each width" do
    source = <<-'CRYSTAL'
      puts 0.0
      puts -0.0
      puts 1.0 / 0.0
      puts -1.0 / 0.0
      puts 0.0 / 0.0
      puts 0.0_f32
      puts -0.0_f32
      puts 1.0_f32 / 0.0_f32
      puts -1.0_f32 / 0.0_f32
      puts 0.0_f32 / 0.0_f32
      CRYSTAL
    expected = "0.0\n-0.0\nInfinity\n-Infinity\nNaN\n0.0\n-0.0\nInfinity\n-Infinity\nNaN\n"
    run_managed_source(source).should eq(expected)
  end
end
