require "spec"

# Distinct keys start in the last bucket, so the second key probes bucket zero.
private class LastBucketKey
  def initialize(@bits : UInt64 = UInt64::MAX)
  end

  def hash : UInt64
    @bits
  end
end

private def full_cluster : Hash(LastBucketKey, UInt8)
  hash = Hash(LastBucketKey, UInt8).new(initial_capacity: 32)
  32_u8.times { |value| hash[LastBucketKey.new(63_u64)] = value }
  hash
end

private def wrapped_hash
  hash = Hash(LastBucketKey, Int32).new(initial_capacity: 32)
  first = LastBucketKey.new
  second = LastBucketKey.new
  hash[first] = 1
  hash[second] = 2
  {hash, first, second}
end

describe Crystal::HashIndices do
  describe ".checked_power" do
    it "retains the power of an indexed table" do
      Crystal::HashIndices.fit_in_indices(0_u32, 3_u8).should eq(0_u32)
      Crystal::HashIndices.next_index(7_u32, 3_u8).should eq(0_u32)
      Crystal::HashIndices.checked_power(6_u8).should eq(6_u8)
    end

    context "at the boundary of the largest table" do
      it "masks and wraps the last bucket at the maximum power without allocating the table" do
        power = Crystal::HashIndices.checked_power(28_u8)
        power.should eq(28_u8)
        last = Crystal::HashIndices.fit_in_indices(UInt32::MAX, power)
        typeof(last).should eq(UInt32)
        last.should eq(268_435_455_u32)
        Crystal::HashIndices.next_index(268_435_454_u32, power).should eq(last)
        Crystal::HashIndices.next_index(last, power).should eq(0_u32)
        Crystal::HashIndices.fit_in_indices(268_435_456_u32, power).should eq(0_u32)
      end
    end

    context "just past the boundary for growth" do
      it "refuses another doubling" do
        expect_raises(OverflowError, "Maximum Hash size reached") { Crystal::HashIndices.checked_power(29_u8) }
      end
    end
  end

  describe ".initial_power" do
    it "rounds up from the minimum capacity" do
      Crystal::HashIndices.initial_power(Int32::MIN).should eq(4_u8)
      Crystal::HashIndices.initial_power(8).should eq(4_u8)
      Crystal::HashIndices.initial_power(9).should eq(5_u8)
    end

    context "at the boundary of the largest capacity hint" do
      it "allows half as many entries as buckets" do
        Crystal::HashIndices.initial_power(134_217_728).should eq(28_u8)
      end
    end

    context "just past the boundary of the largest capacity hint" do
      it "refuses the next entry before either buffer is allocated" do
        expect_raises(OverflowError, "Maximum Hash size reached") { Crystal::HashIndices.initial_power(134_217_729) }
        expect_raises(OverflowError, "Maximum Hash size reached") { Crystal::HashIndices.initial_power(Int32::MAX) }
      end
    end
  end

  describe ".empty_index" do
    it "finds the first hole after a wrapped cluster" do
      hash, _, _ = wrapped_hash
      Crystal::HashIndices.empty_index(hash.@indices, 1_u8, UInt32::MAX, 6_u8).should eq(1_u32)
    end

    context "at the boundary of the last bucket" do
      it "selects that bucket while it is free" do
        hash = Hash(LastBucketKey, UInt8).new(initial_capacity: 32)
        Crystal::HashIndices.empty_index(hash.@indices, 1_u8, UInt32::MAX, 6_u8).should eq(63_u32)
      end
    end

    context "just past the boundary of the last bucket" do
      it "locates bucket zero without inserting the missing key" do
        hash = Hash(LastBucketKey, UInt8).new(initial_capacity: 32)
        hash[LastBucketKey.new] = 1_u8
        Crystal::HashIndices.empty_index(hash.@indices, 1_u8, UInt32::MAX, 6_u8).should eq(0_u32)
        hash[LastBucketKey.new]?.should be_nil
      end
    end
  end

  describe ".indices_bytesize" do
    it "uses the smallest width for an indexed hash" do
      Crystal::HashIndices.indices_bytesize(64_u32).should eq(1_u8)
    end

    context "at the boundary of each width" do
      it "retains the current width through the last supported power" do
        Crystal::HashIndices.indices_bytesize(256_u32).should eq(1_u8)
        Crystal::HashIndices.indices_bytesize(65_536_u32).should eq(2_u8)
        Crystal::HashIndices.indices_bytesize(268_435_456_u32).should eq(4_u8)
      end
    end

    context "just past the boundary of each width" do
      it "widens the bucket or refuses a power beyond the allocation limit" do
        Crystal::HashIndices.indices_bytesize(257_u32).should eq(2_u8)
        Crystal::HashIndices.indices_bytesize(65_537_u32).should eq(4_u8)
        expect_raises(OverflowError, "Maximum Hash size reached") { Crystal::HashIndices.checked_power(29_u8) }
      end
    end
  end

  describe ".malloc_indices" do
    it "allocates an empty bucket for each position" do
      indices = Crystal::HashIndices.malloc_indices(2_u32, 2_u8)
      indices[0].should eq(0)
      indices[3].should eq(0)
    end

    context "at the boundary of a four-byte bucket" do
      it "reserves all four bytes for each slot" do
        indices = Crystal::HashIndices.malloc_indices(2_u32, 4_u8)
        indices[7] = 42_u8
        indices[7].should eq(42_u8)
        indices[3].should eq(0)
      end
    end

    context "just past the boundary of a UInt32 byte count" do
      it "raises on the first overflowing product" do
        expect_raises(OverflowError) { Crystal::HashIndices.malloc_indices(1_073_741_824_u32, 4_u8) }
      end
    end
  end

  describe ".copy_indices" do
    it "owns a fresh buffer independent of the original" do
      hash, _, _ = wrapped_hash
      copy = Crystal::HashIndices.copy_indices(hash.@indices, 64_u32, 1_u8)
      hash.clear
      copy[0].should eq(2)
      copy[63].should eq(1)
    end

    context "at the boundary of a multi-byte copy" do
      it "includes the last byte of the last requested bucket" do
        indices = Crystal::HashIndices.malloc_indices(2_u32, 2_u8)
        indices[3] = 99_u8
        copy = Crystal::HashIndices.copy_indices(indices, 2_u32, 2_u8)
        copy[3].should eq(99_u8)
      end
    end

    context "just past the boundary of a copied cluster" do
      it "keeps the first missing key absent in the copy" do
        hash, first, second = wrapped_hash
        copy = hash.dup
        hash.delete(first)
        copy[first]?.should eq(1)
        copy[second]?.should eq(2)
        copy[LastBucketKey.new]?.should be_nil
      end
    end
  end

  describe ".clear_indices" do
    it "clears a populated bucket" do
      indices = Crystal::HashIndices.malloc_indices(1_u32, 4_u8)
      Crystal::HashIndices.set_index(indices, 4_u8, 0_u32, 32_768)
      Crystal::HashIndices.clear_indices(indices, 1_u32, 4_u8)
      Crystal::HashIndices.get_index(indices, 4_u8, 0_u32).should eq(-1)
    end

    context "at the boundary of a partial clear" do
      it "leaves the adjacent bucket intact" do
        indices = Crystal::HashIndices.malloc_indices(2_u32, 2_u8)
        indices[1] = 1_u8
        indices[2] = 2_u8
        Crystal::HashIndices.clear_indices(indices, 1_u32, 2_u8)
        indices[1].should eq(0)
        indices[2].should eq(2)
      end
    end

    context "just past the boundary of the wrapped cluster" do
      it "removes both keys before the next insertion" do
        hash, first, second = wrapped_hash
        hash.clear
        hash[first]?.should be_nil
        hash[second]?.should be_nil
        hash.@indices[63].should eq(0)
        hash.@indices[0].should eq(0)
        hash[second] = 3
        hash.@indices[63].should eq(1)
        hash[second]?.should eq(3)
      end
    end
  end

  describe ".resize" do
    it "allocates a zeroed table for the first indexed insertion" do
      indices = Crystal::HashIndices.resize(Pointer(UInt8).null, 64_u32, 1_u8)
      indices[0].should eq(0)
      indices[63].should eq(0)
    end

    context "at the boundary before growing" do
      it "retains the last slot until the new table is cleared" do
        indices = Crystal::HashIndices.malloc_indices(64_u32, 1_u8)
        Crystal::HashIndices.set_index(indices, 1_u8, 63_u32, 31)
        indices[63].should eq(32)
        grown = Crystal::HashIndices.resize(indices, 128_u32, 1_u8)
        grown[63].should eq(32)
        Crystal::HashIndices.clear_indices(grown, 128_u32, 1_u8)
        grown[63].should eq(0)
        grown[127].should eq(0)
      end
    end

    context "just past the boundary of the linear scan" do
      it "indexes the seventeenth key while the next one is still absent" do
        hash = Hash(UInt8, UInt8).new
        16_u8.times { |key| hash[key] = key }
        hash.@indices.null?.should be_true
        hash[16_u8] = 16_u8
        hash.@indices.null?.should be_false
        hash[16_u8]?.should eq(16_u8)
        hash[17_u8]?.should be_nil
        16_u8.times { |key| hash[key]?.should eq(key) }
      end
    end
  end

  describe ".get_index" do
    it "reads zero-based entry positions" do
      hash, _, _ = wrapped_hash
      Crystal::HashIndices.get_index(hash.@indices, 1_u8, 0_u32).should eq(1)
    end

    context "at the boundary of the last bucket" do
      it "distinguishes the first entry from an empty bucket" do
        hash, _, _ = wrapped_hash
        Crystal::HashIndices.get_index(hash.@indices, 1_u8, 63_u32).should eq(0)
      end
    end

    context "just past the boundary of the cluster" do
      it "returns the signed sentinel for an absent entry" do
        hash, _, _ = wrapped_hash
        Crystal::HashIndices.get_index(hash.@indices, 1_u8, 1_u32).should eq(-1)
        hash[LastBucketKey.new]?.should be_nil
      end
    end
  end

  describe ".set_index" do
    it "stores one-based positions" do
      indices = Crystal::HashIndices.malloc_indices(1_u32, 1_u8)
      Crystal::HashIndices.set_index(indices, 1_u8, 0_u32, 0)
      indices[0].should eq(1)
    end

    context "at the boundary of each entry width" do
      it "round trips the last legal entry and clears it" do
        { {1_u8, 127}, {2_u8, 32_767}, {4_u8, 134_217_727} }.each do |width, entry|
          indices = Crystal::HashIndices.malloc_indices(1_u32, width)
          Crystal::HashIndices.get_index(indices, width, 0_u32).should eq(-1)
          Crystal::HashIndices.set_index(indices, width, 0_u32, entry)
          Crystal::HashIndices.get_index(indices, width, 0_u32).should eq(entry)
          Crystal::HashIndices.set_index(indices, width, 0_u32, -1)
          Crystal::HashIndices.get_index(indices, width, 0_u32).should eq(-1)
        end
      end
    end

    context "just past the boundary of one-based Int32 storage" do
      it "rejects overflow before writing the slot" do
        indices = Crystal::HashIndices.malloc_indices(1_u32, 4_u8)
        expect_raises(OverflowError) { Crystal::HashIndices.set_index(indices, 4_u8, 0_u32, Int32::MAX) }
        Crystal::HashIndices.get_index(indices, 4_u8, 0_u32).should eq(-1)
      end
    end
  end
end

describe Hash do
  describe ".new" do
    it "keeps zero capacity unallocated" do
      hash = Hash(UInt8, UInt8).new(initial_capacity: 0)
      hash.@indices_size_pow2.should eq(0_u8)
      hash.@indices.null?.should be_true
    end

    context "at the boundary of the minimum reservation" do
      it "keeps eight entries and rounds nine up to sixteen" do
        Hash(UInt8, UInt8).new(initial_capacity: 8).@indices_size_pow2.should eq(4_u8)
        Hash(UInt8, UInt8).new(initial_capacity: 9).@indices_size_pow2.should eq(5_u8)
      end
    end

    context "just past the boundary of the largest reservation" do
      it "refuses the first oversized hint before allocating" do
        expect_raises(OverflowError, "Maximum Hash size reached") { Hash(UInt8, UInt8).new(initial_capacity: 134_217_729) }
      end
    end
  end

  describe "#[]=" do
    it "restarts the 33rd probe under the enlarged mask before any rewrite" do
      hash = full_cluster
      list_of_keys = hash.keys
      trigger = LastBucketKey.new(127_u64)
      hash.size.should eq(32)
      hash.@indices_size_pow2.should eq(6_u8)
      hash.@indices[63].should eq(1)
      hash.@indices[30].should eq(32)
      hash.@indices[31].should eq(0)
      hash[trigger]?.should be_nil

      # With six bits the trigger probes 63, 0..30 and stops at 31.
      # With seven bits the old cluster moves to 63..94 and 127 is free.
      hash[trigger] = 32_u8
      hash.@indices_size_pow2.should eq(7_u8)
      hash.size.should eq(33)
      hash.@indices[127].should eq(33)
      hash[trigger]?.should eq(32_u8)
      hash.@indices[31].should eq(0)
      hash.@indices[95].should eq(0)
      32_u8.times do |position|
        hash.@indices[63_u8 + position].should eq(position + 1_u8)
        hash[list_of_keys[position]]?.should eq(position)
      end
      hash.keys.should eq(list_of_keys << trigger)
    end

    it "uses the compacted entry index when exactly half of a full table was deleted" do
      hash = full_cluster
      list_of_keys = hash.keys
      trigger = LastBucketKey.new(127_u64)
      hash.@indices_size_pow2.should eq(6_u8)
      hash.@indices[63].should eq(1)
      16_u8.times { |position| hash.delete(list_of_keys[position]).should eq(position) }
      hash.size.should eq(16)
      hash.@deleted_count.should eq(16)
      hash.@first.should eq(16)
      hash.@indices[63].should eq(17)
      hash.@indices[14].should eq(32)
      hash.@indices[15].should eq(0)
      hash[trigger]?.should be_nil

      hash[trigger] = 32_u8
      hash.@indices_size_pow2.should eq(6_u8)
      hash.@deleted_count.should eq(0)
      hash.@first.should eq(0)
      hash.size.should eq(17)
      hash.@indices[63].should eq(1)
      hash.@indices[14].should eq(16)
      hash.@indices[15].should eq(17)
      hash[trigger]?.should eq(32_u8)
      16_u8.times do |position|
        hash[list_of_keys[position]]?.should be_nil
        survivor = position + 16_u8
        hash[list_of_keys[survivor]]?.should eq(survivor)
      end
      hash.keys.should eq(list_of_keys[16, 16] << trigger)
    end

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
