require "spec"

describe "Hash bounded scan boundaries" do
  it "handles an empty hash (0 entries)" do
    hash = Hash(Int32, Int32).new
    hash.@indices.null?.should be_true
    visited = [] of {Int32, Int32}
    hash.each { |key, value| visited << {key, value} }
    visited.should be_empty
    hash[0]?.should be_nil
    hash.delete(0).should be_nil
  end

  it "handles a hash emptied by deletion (0 live entries with non-zero @first)" do
    hash = {1 => 10}
    hash.delete(1).should eq(10)
    hash.empty?.should be_true
    visited = [] of {Int32, Int32}
    hash.each { |key, value| visited << {key, value} }
    visited.should be_empty
  end

  it "handles a single entry (1 entry) and deleting during scan" do
    hash = {42 => 100}
    hash.@indices.null?.should be_true
    visited = [] of {Int32, Int32}
    hash.each do |key, value|
      visited << {key, value}
      hash.delete(key)
    end
    visited.should eq([{42, 100}])
    hash.empty?.should be_true
  end

  it "stops at the snapshotted scan limit when a single-entry scan appends a new key" do
    hash = {1 => 10}
    visited = [] of Int32
    hash.each do |key, _|
      visited << key
      hash[2] = 20 if key == 1
    end
    visited.should eq([1])
    hash.keys.should eq([1, 2])
  end

  it "handles the exact linear-scan bound (16 entries)" do
    hash = Hash(Int32, Int32).new
    16.times { |index| hash[index] = index * 10 }
    hash.size.should eq(16)
    hash.@indices.null?.should be_true

    visited = [] of Int32
    hash.each { |key, _| visited << key }
    visited.should eq((0...16).to_a)

    hash[0].should eq(0)
    hash[15].should eq(150)
    hash[16]?.should be_nil

    # Deleting entries during scan keeps the original upper bound of 16.
    deleted_during_scan = [] of Int32
    hash.each do |key, _|
      deleted_during_scan << key
      hash.delete(key) if key.even?
    end
    deleted_during_scan.should eq((0...16).to_a)
    hash.keys.should eq((0...16).select(&.odd?))
  end

  it "handles one past the linear-scan bound (17 entries)" do
    hash = Hash(Int32, Int32).new
    17.times { |index| hash[index] = index * 10 }
    hash.size.should eq(17)
    hash.@indices.null?.should be_false

    visited = [] of Int32
    hash.each { |key, _| visited << key }
    visited.should eq((0...17).to_a)

    hash[0].should eq(0)
    hash[15].should eq(150)
    hash[16].should eq(160)
    hash[17]?.should be_nil

    # Deleting entries during scan keeps the original upper bound of 17.
    deleted_during_scan = [] of Int32
    hash.each do |key, _|
      deleted_during_scan << key
      hash.delete(key) if key.odd?
    end
    deleted_during_scan.should eq((0...17).to_a)
    hash.keys.should eq((0...17).select(&.even?))
  end
end
