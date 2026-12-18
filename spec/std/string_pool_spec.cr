require "spec"
require "string_pool"

describe StringPool do
  it "is empty" do
    pool = StringPool.new
    pool.empty?.should be_true
    pool.size.should eq(0)
  end

  it "gets string" do
    pool = StringPool.new
    s1 = pool.get "foo"
    s2 = pool.get "foo"

    s1.should eq("foo")
    s2.should eq("foo")
    s1.should be(s2)
    pool.size.should eq(1)
  end

  it "gets string IO" do
    pool = StringPool.new
    io = IO::Memory.new "foo"

    s1 = pool.get io
    s2 = pool.get "foo"

    s1.should eq("foo")
    s2.should eq("foo")
    s1.should be(s2)
    pool.size.should eq(1)
  end

  it "gets slice" do
    pool = StringPool.new
    slice = Bytes.new(3, 'a'.ord.to_u8)

    s1 = pool.get(slice)
    s2 = pool.get(slice)

    s1.should eq("aaa")
    s2.should eq("aaa")
    s1.should be(s2)
    pool.size.should eq(1)
  end

  it "gets pointer with size" do
    pool = StringPool.new
    slice = Bytes.new(3, 'a'.ord.to_u8)

    s1 = pool.get(slice.to_unsafe, slice.size)
    s2 = pool.get(slice.to_unsafe, slice.size)

    s1.should eq("aaa")
    s2.should eq("aaa")
    s1.should be(s2)
    pool.size.should eq(1)
  end

  it "#get?" do
    pool = StringPool.new
    str = "foo"

    pool.get?(str).should be_nil
    pool.get?(str.to_slice).should be_nil
    pool.get?(str.to_unsafe, str.bytesize).should be_nil
    pool.get?(IO::Memory.new(str)).should be_nil

    s = pool.get(str)

    pool.get?(str).should be(s)
    pool.get?(str.to_slice).should be(s)
    pool.get?(str.to_unsafe, str.bytesize).should be(s)
    pool.get?(IO::Memory.new(str)).should be(s)

    pool.size.should eq(1)
  end

  it "puts many" do
    pool = StringPool.new
    10_000.times do |i|
      pool.get(i.to_s)
    end
    pool.size.should eq(10_000)
  end

  it "can be created with larger initial capacity" do
    pool = StringPool.new(initial_capacity: 32)
    s1 = pool.get "foo"
    s2 = pool.get "foo"
    s1.should be(s2)
    pool.size.should eq(1)
  end

  it "doesn't fail if initial capacity is too small" do
    pool = StringPool.new(initial_capacity: 0)
    100.times do |i|
      pool.get(i.to_s)
    end
    pool.size.should eq(100)
  end

  it "doesn't fail if initial capacity is not a power of 2" do
    pool = StringPool.new(initial_capacity: 17)
    100.times do |i|
      pool.get(i.to_s)
    end
    pool.size.should eq(100)
  end

  it "preserves object identity across multiple grows from capacity 8" do
    pool = StringPool.new(initial_capacity: 8)
    interned = Array(String).new(4096)
    grow_points = {7, 13, 25, 49, 97, 193, 385, 769, 1537, 3073}

    4096.times do |i|
      key = i.to_s
      entry = pool.get(key)
      interned << entry

      if grow_points.includes?(pool.size)
        interned.each do |stored|
          pool.get?(stored).should be(stored)
        end
      end
    end

    pool.size.should eq(4096)
    interned.each do |stored|
      pool.get?(stored).should be(stored)
      pool.get(stored).should be(stored)
    end
    pool.size.should eq(4096)
  end

  describe "grow boundary" do
    it "preserves every entry one key before, at, and one key after grow" do
      # Deterministic unreachable-slot case at capacity 8 -> 16 (threshold 6):
      # keys 0..5 occupy slots 0..5 in both capacity 8 and capacity 16;
      # key 6 hashes to slot 6 under mask 7 and slot 14 under mask 15.
      pool = StringPool.new(initial_capacity: 8)
      counter = 0
      interned = Array(String).new(8)

      6.times do |slot|
        key, counter = key_with_low_bits(15_u64, slot.to_u64, counter)
        interned << pool.get(key)
      end

      # One key before grow (6th key inserted; pool is at threshold 6 of 8)
      pool.size.should eq(6)
      interned.each do |stored|
        pool.get?(stored).should be(stored)
        pool.get(stored).should be(stored)
      end
      pool.size.should eq(6)

      # Exact grow point (7th key triggers rehash 8 -> 16)
      grow_key, counter = key_with_low_bits(15_u64, 14_u64, counter)
      grow_entry = pool.get(grow_key)
      interned << grow_entry
      pool.size.should eq(7)
      interned.each do |stored|
        pool.get?(stored).should be(stored)
        pool.get(stored).should be(stored)
      end

      # One key after grow (8th key inserted into capacity 16)
      after_key, _ = key_with_low_bits(15_u64, 14_u64, counter)
      after_entry = pool.get(after_key)
      interned << after_entry
      pool.size.should eq(8)
      interned.each do |stored|
        pool.get?(stored).should be(stored)
        pool.get(stored).should be(stored)
      end
    end

    it "does not overwrite an existing entry when grow moves it into the pre-grow free slot" do
      # Under capacity 8, inserting low-4-bit targets [3, 3, 4, 2, 2, 2] fills
      # slots [3, 4, 5, 2, 0, 1] and leaves slot 6 empty. Rehash to capacity 16
      # walks old slots 0..5 in order and places the second target-3 key at slot 6.
      # A 7th key with (hash & 15) == 6 has pre-grow index 6 and must reprobe past slot 6.
      pool = StringPool.new(initial_capacity: 8)
      counter = 0
      interned = Array(String).new(8)

      {3_u64, 3_u64, 4_u64, 2_u64, 2_u64, 2_u64}.each do |target|
        key, counter = key_with_low_bits(15_u64, target, counter)
        interned << pool.get(key)
      end

      grow_key, counter = key_with_low_bits(15_u64, 6_u64, counter)
      interned << pool.get(grow_key)
      pool.size.should eq(7)
      interned.each do |stored|
        pool.get?(stored).should be(stored)
        pool.get(stored).should be(stored)
      end

      after_key, _ = key_with_low_bits(15_u64, 6_u64, counter)
      interned << pool.get(after_key)
      pool.size.should eq(8)
      interned.each do |stored|
        pool.get?(stored).should be(stored)
        pool.get(stored).should be(stored)
      end
    end
  end

  it "stays within allocation budget on hits and on grow reprobe" do
    # Pre-allocate keys and pools outside the measured windows.
    seed_keys = Array(String).new(6) { |i| "k#{i}" }
    grow_key = "abcd"
    post_grow_keys = seed_keys + [grow_key]

    # Warm up hasher, GC stats, and StringPool grow path once.
    warmup = StringPool.new(initial_capacity: 8)
    seed_keys.each { |k| warmup.get(k) }
    warmup.get(grow_key)

    # Hits at the exact grow boundary (@size == 6 for capacity 8) must stay
    # below 1 byte/lookup in aggregate GC.stats.total_bytes (which includes
    # Boehm thread-local refill batches).
    boundary_pool = StringPool.new(initial_capacity: 8)
    seed_keys.each { |k| boundary_pool.get(k) }
    before_hits = GC.stats.total_bytes
    sink = 0
    3_000.times do
      seed_keys.each do |k|
        sink &+= boundary_pool.get(k).bytesize
        if hit = boundary_pool.get?(k)
          sink &+= hit.bytesize
        end
      end
    end
    # 36,000 lookups; even one 16-byte allocation per lookup would exceed 576,000 bytes.
    (GC.stats.total_bytes - before_hits).should be < 32_768
    sink.should_not eq(0)

    # Trigger grow (8 -> 16) and verify post-growth hits also stay within budget.
    boundary_pool.get(grow_key)
    before_post_grow_hits = GC.stats.total_bytes
    post_grow_sink = 0
    3_000.times do
      post_grow_keys.each do |k|
        post_grow_sink &+= boundary_pool.get(k).bytesize
        if hit = boundary_pool.get?(k)
          post_grow_sink &+= hit.bytesize
        end
      end
    end
    # 42,000 lookups; even one 16-byte allocation per lookup would exceed 672,000 bytes.
    (GC.stats.total_bytes - before_post_grow_hits).should be < 32_768
    post_grow_sink.should_not eq(0)

    # Compare 10,000 growing inserts (rehash + reprobe + String.new) against
    # 10,000 direct rehash + String.new baselines. Using N = 10,000 keeps
    # Boehm GC thread-local free-list refill jitter (< 1 page per size class)
    # well below one 16-byte allocation per grow (160,000 bytes).
    count = 10_000
    baseline_pools = Array(StringPool).new(count) do
      p = StringPool.new(initial_capacity: 8)
      seed_keys.each { |k| p.get(k) }
      p
    end
    test_pools = Array(StringPool).new(count) do
      p = StringPool.new(initial_capacity: 8)
      seed_keys.each { |k| p.get(k) }
      p
    end

    before_baseline = GC.stats.total_bytes
    baseline_sink = 0
    baseline_pools.each do |p|
      p.rehash
      baseline_sink &+= String.new(grow_key.to_unsafe, grow_key.bytesize).bytesize
    end
    baseline_bytes = GC.stats.total_bytes - before_baseline

    before_grow = GC.stats.total_bytes
    grow_sink = 0
    test_pools.each do |p|
      grow_sink &+= p.get(grow_key).bytesize
    end
    grow_bytes = GC.stats.total_bytes - before_grow

    baseline_sink.should eq(grow_sink)
    # 10,000 grows; even one extra 16-byte allocation per grow would add >= 160,000 bytes.
    (grow_bytes.to_i64 - baseline_bytes.to_i64).should be < (count * 8)
  end
end

private def key_with_low_bits(mask : UInt64, target : UInt64, start : Int32) : {String, Int32}
  counter = start
  loop do
    candidate = "k#{counter}"
    counter += 1
    hash = candidate.to_slice.hash(Crystal::Hasher.new).result | 0x8000000000000000_u64
    return {candidate, counter} if (hash & mask) == target
  end
end
