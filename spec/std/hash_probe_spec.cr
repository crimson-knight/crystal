require "spec"

# Distinct keys start in the last bucket, so the second key probes bucket zero.
private class LastBucketKey
  def hash : UInt64
    UInt64::MAX
  end
end

private def wrapped_hash
  hash = Hash(LastBucketKey, Int32).new(initial_capacity: 32)
  first = LastBucketKey.new
  second = LastBucketKey.new
  hash[first] = 1
  hash[second] = 2
  {hash, first, second}
end

describe Hash do
  describe "#[]=" do
    it "places colliding entries in consecutive one-based slots" do
      hash, _, _ = wrapped_hash
      hash.@indices[63].should eq(1)
      hash.@indices[0].should eq(2)
      hash.@indices[1].should eq(0)
    end

    context "at the boundary of the last bucket" do
      it "updates the first key in place" do
        hash, first, second = wrapped_hash
        hash[first] = 10
        hash.keys.should eq([first, second])
        hash.values.should eq([10, 2])
      end
    end

    context "just past the boundary at bucket zero" do
      it "updates the displaced key and leaves the next key absent" do
        hash, _, second = wrapped_hash
        hash[second] = 20
        hash.values.should eq([1, 20])
        hash[LastBucketKey.new]?.should be_nil
      end
    end
  end

  describe "#put" do
    it "inserts after a wrapped probe" do
      hash, _, _ = wrapped_hash
      hash.put(LastBucketKey.new, 3) { 0 }.should eq(0)
      hash.values.should eq([1, 2, 3])
    end

    context "at the boundary of the last bucket" do
      it "returns the previous value" do
        hash, first, _ = wrapped_hash
        hash.put(first, 10) { 0 }.should eq(1)
        hash[first].should eq(10)
      end
    end

    context "just past the boundary at bucket zero" do
      it "yields only for a new key" do
        hash, _, second = wrapped_hash
        hash.put(second, 20) { nil }.should eq(2)
        hash.put(LastBucketKey.new, 30) { nil }.should be_nil
        hash.values.should eq([1, 20, 30])
      end
    end
  end

  describe "#put_if_absent" do
    it "reinserts a deleted key at the end" do
      hash, first, _ = wrapped_hash
      hash.delete(first)
      hash.put_if_absent(first, 10).should eq(10)
      hash.values.should eq([2, 10])
    end

    context "at the boundary of the last bucket" do
      it "retains the existing entry" do
        hash, first, _ = wrapped_hash
        hash.put_if_absent(first, 10).should eq(1)
        hash[first].should eq(1)
      end
    end

    context "just past the boundary at bucket zero" do
      it "retains the displaced key and inserts a missing key" do
        hash, _, second = wrapped_hash
        hash.put_if_absent(second, 20).should eq(2)
        third = LastBucketKey.new
        hash[third]?.should be_nil
        hash.put_if_absent(third, 3).should eq(3)
        hash.values.should eq([1, 2, 3])
      end
    end
  end

  describe "#update" do
    it "updates the key moved by deletion" do
      hash, first, second = wrapped_hash
      hash.delete(first)
      hash.update(second) { 3 }.should eq(2)
      hash[second].should eq(3)
    end

    context "at the boundary of the last bucket" do
      it "returns the old value and stores the new value" do
        hash, first, _ = wrapped_hash
        hash.update(first) { 10 }.should eq(1)
        hash[first].should eq(10)
      end
    end

    context "just past the boundary at bucket zero" do
      it "distinguishes a displaced key from a missing key" do
        hash, _, second = wrapped_hash
        hash.update(second) { 20 }.should eq(2)
        expect_raises(KeyError) { hash.update(LastBucketKey.new) { 30 } }
        hash.values.should eq([1, 20])
      end
    end
  end

  describe "#has_key?" do
    it "finds a key after rebuilding the table" do
      hash, _, second = wrapped_hash
      hash.rehash
      hash.has_key?(second).should be_true
    end

    context "at the boundary of the last bucket" do
      it "finds the original key" do
        hash, first, _ = wrapped_hash
        hash.has_key?(first).should be_true
      end
    end

    context "just past the boundary at bucket zero" do
      it "stops at the first empty bucket" do
        hash, _, second = wrapped_hash
        hash.has_key?(second).should be_true
        hash.has_key?(LastBucketKey.new).should be_false
      end
    end
  end

  describe "#fetch" do
    it "finds the key moved into the first slot" do
      hash, first, second = wrapped_hash
      hash.delete(first)
      hash.fetch(second, 0).should eq(2)
    end

    context "at the boundary of the last bucket" do
      it "returns the stored value" do
        hash, first, _ = wrapped_hash
        hash.fetch(first, nil).should eq(1)
      end
    end

    context "just past the boundary at bucket zero" do
      it "returns the fallback only for a missing key" do
        hash, _, second = wrapped_hash
        hash.fetch(second, nil).should eq(2)
        hash.fetch(LastBucketKey.new, nil).should be_nil
      end
    end
  end

  describe "#select" do
    it "returns colliding keys in request order" do
      hash, first, second = wrapped_hash
      hash.select([second, first]).values.should eq([2, 1])
    end

    context "at the boundary of the last bucket" do
      it "selects the original key" do
        hash, first, _ = wrapped_hash
        hash.select([first]).values.should eq([1])
      end
    end

    context "just past the boundary at bucket zero" do
      it "selects the displaced key and skips a missing key" do
        hash, _, second = wrapped_hash
        missing = LastBucketKey.new
        selected = hash.select([missing, second])
        selected.values.should eq([2])
        selected[missing]?.should be_nil
      end
    end
  end

  describe "#delete" do
    it "preserves the tail of a three-key cluster" do
      hash, first, second = wrapped_hash
      third = LastBucketKey.new
      hash[third] = 3
      hash.delete(second)
      hash[first].should eq(1)
      hash[third].should eq(3)
    end

    context "at the boundary of the last bucket" do
      it "closes the gap while keeping the displaced key reachable" do
        hash, first, second = wrapped_hash
        hash.delete(first).should eq(1)
        hash[second].should eq(2)
      end
    end

    context "just past the boundary at bucket zero" do
      it "deletes the displaced entry exactly once" do
        hash, first, second = wrapped_hash
        hash.delete(second).should eq(2)
        hash.delete(second).should be_nil
        hash[first].should eq(1)
      end
    end
  end

  describe "#rehash" do
    it "rebuilds a cleared table" do
      hash, first, _ = wrapped_hash
      hash.clear
      hash[first] = 3
      hash.rehash
      hash[first].should eq(3)
    end

    context "at the boundary of the last bucket" do
      it "preserves order while rebuilding the wrapped cluster" do
        hash, first, second = wrapped_hash
        hash.rehash
        hash.keys.should eq([first, second])
        hash[second].should eq(2)
      end
    end

    context "just past the boundary after deletion" do
      it "reuses the last bucket without restoring a deleted entry" do
        hash, first, second = wrapped_hash
        hash.delete(first)
        hash.rehash
        hash[first]?.should be_nil
        hash[second].should eq(2)
      end
    end
  end

  describe "#reject!" do
    it "removes both colliding entries in one pass" do
      hash, _, _ = wrapped_hash
      hash.reject! { true }
      hash.should be_empty
    end

    context "at the boundary of the last bucket" do
      it "moves the next key into the gap" do
        hash, first, second = wrapped_hash
        hash.reject! { |key| key == first }
        hash[second].should eq(2)
      end
    end

    context "just past the boundary at bucket zero" do
      it "removes the displaced entry" do
        hash, first, second = wrapped_hash
        hash.reject! { |key| key == second }
        hash[second]?.should be_nil
        hash[first].should eq(1)
      end
    end
  end

  describe "#shift" do
    it "returns the oldest remaining key after deletion" do
      hash, first, second = wrapped_hash
      hash.delete(first)
      hash.shift.should eq({second, 2})
    end

    context "at the boundary of the last bucket" do
      it "removes the first key and leaves the second accessible" do
        hash, first, second = wrapped_hash
        hash.shift.should eq({first, 1})
        hash[second].should eq(2)
      end
    end

    context "just past the boundary after the displaced key" do
      it "raises on the empty table" do
        hash, _, second = wrapped_hash
        hash.shift
        hash.shift.should eq({second, 2})
        expect_raises(IndexError) { hash.shift }
      end
    end
  end
end
