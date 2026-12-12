# crystal: strict

class StringPool
  # Creates a new empty string pool.
  #
  # The *initial_capacity* is useful to avoid unnecessary reallocations
  # of the internal buffers in case of growth. If you have an estimate
  # of the maximum number of elements the pool will hold it should
  # be initialized with that capacity for improved performance.
  # Inputs lower than 8 are ignored.
  #
  # ```
  # pool = StringPool.new(256)
  # pool.size # => 0
  # ```
  def initialize(initial_capacity : Int32 = 8)
    @capacity = initial_capacity >= 8 ? Math.pw2ceil(initial_capacity) : 8
    @hashes = Pointer(UInt64).malloc(@capacity, 0_u64)
    @values = Pointer(String).malloc(@capacity, "")
    @size = 0
  end

  # Returns `true` if the `StringPool` has no element otherwise returns `false`.
  #
  # ```
  # require "string_pool"
  #
  # pool = StringPool.new
  # pool.empty? # => true
  # pool.get("crystal")
  # pool.empty? # => false
  # ```
  def empty? : Bool
    @size == 0
  end

  # Returns a `String` with the contents of the given *slice*.
  #
  # If a string with those contents was already present in the pool, that one is returned.
  # Otherwise a new string is created, put in the pool and returned.
  #
  # ```
  # require "string_pool"
  #
  # pool = StringPool.new
  # ptr = Pointer.malloc(9) { |i| ('a'.ord + i).to_u8 }
  # slice = Slice.new(ptr, 3)
  # pool.empty? # => true
  # pool.get(slice)
  # pool.empty? # => false
  # ```
  def get(slice : Bytes) : String
    get slice.to_unsafe, slice.size
  end

  # Returns a `String` with the contents of the given *slice*, or `nil` if no
  # such string exists in the pool.
  #
  # ```
  # require "string_pool"
  #
  # pool = StringPool.new
  # bytes = "abc".to_slice
  # pool.get?(bytes) # => nil
  # pool.empty?      # => true
  # pool.get(bytes)  # => "abc"
  # pool.empty?      # => false
  # pool.get?(bytes) # => "abc"
  # ```
  def get?(slice : Bytes) : String?
    get? slice.to_unsafe, slice.size
  end

  # Returns a `String` with the contents given by the pointer *str* of size *len*.
  #
  # If a string with those contents was already present in the pool, that one is returned.
  # Otherwise a new string is created, put in the pool and returned.
  #
  # ```
  # require "string_pool"
  #
  # pool = StringPool.new
  # pool.get("hey".to_unsafe, 3)
  # pool.size # => 1
  # ```
  def get(str : UInt8*, len : Int) : String
    hash = hash(str, len)
    get(hash, str, len) do |index|
      if @size >= @capacity // 4 * 3
        rehash
        index = find_empty_slot(hash)
      end
      @size += 1
      entry = String.new(str, len)
      @hashes[index] = hash
      @values[index] = entry
      entry
    end
  end

  # Returns a `String` with the contents given by the pointer *str* of size
  # *len*, or `nil` if no such string exists in the pool.
  #
  # ```
  # require "string_pool"
  #
  # pool = StringPool.new
  # pool.get?("hey".to_unsafe, 3) # => nil
  # pool.empty?                   # => true
  # pool.get("hey".to_unsafe, 3)  # => "hey"
  # pool.empty?                   # => false
  # pool.get?("hey".to_unsafe, 3) # => "hey"
  # ```
  def get?(str : UInt8*, len : Int) : String?
    hash = hash(str, len)
    get(hash, str, len) { nil }
  end

  private def find_empty_slot(hash : UInt64) : UInt64
    mask = (@capacity - 1).to_u64
    index = hash & mask
    next_probe_offset = 1_u64
    while @hashes[index] != 0
      index = (index + next_probe_offset) & mask
      next_probe_offset += 1_u64
    end
    index
  end

  private def put_on_rehash(hash : UInt64, entry : String) : String
    index = find_empty_slot(hash)
    @hashes[index] = hash
    @values[index] = entry
  end

  # Returns a `String` with the contents of the given `IO::Memory`.
  #
  # If a string with those contents was already present in the pool, that one is returned.
  # Otherwise a new string is created, put in the pool and returned.
  #
  # ```
  # require "string_pool"
  #
  # pool = StringPool.new
  # io = IO::Memory.new "crystal"
  # pool.empty? # => true
  # pool.get(io)
  # pool.empty? # => false
  # ```
  def get(str : IO::Memory) : String
    get(str.buffer, str.bytesize)
  end

  # Returns a `String` with the contents of the given `IO::Memory`, or `nil` if
  # no such string exists in the pool.
  #
  # ```
  # require "string_pool"
  #
  # pool = StringPool.new
  # io = IO::Memory.new "crystal"
  # pool.get?(io) # => nil
  # pool.empty?   # => true
  # pool.get(io)  # => "crystal"
  # pool.empty?   # => false
  # pool.get?(io) # => "crystal"
  # ```
  def get?(str : IO::Memory) : String?
    get?(str.buffer, str.bytesize)
  end

  # Returns a `String` with the contents of the given string.
  #
  # If a string with those contents was already present in the pool, that one is returned.
  # Otherwise a new string is created, put in the pool and returned.
  #
  # ```
  # require "string_pool"
  #
  # pool = StringPool.new
  # string = "crystal"
  # pool.empty? # => true
  # pool.get(string)
  # pool.empty? # => false
  # ```
  def get(str : String) : String
    get(str.to_unsafe, str.bytesize)
  end

  # Returns a `String` with the contents of the given string, or `nil` if no
  # such string exists in the pool.
  #
  # ```
  # require "string_pool"
  #
  # pool = StringPool.new
  # string = "crystal"
  # pool.get?(string) # => nil
  # pool.empty?       # => true
  # pool.get(string)  # => "crystal"
  # pool.empty?       # => false
  # pool.get?(string) # => "crystal"
  # ```
  def get?(str : String) : String?
    get?(str.to_unsafe, str.bytesize)
  end

  # Rebuilds the hash based on the current hash values for each key,
  # if values of key objects have changed since they were inserted.
  #
  # Call this method if you modified a string submitted to the pool.
  def rehash : Nil
    if @capacity * 2 <= 0
      raise "Hash table too big"
    end

    old_capacity = @capacity
    old_hashes = @hashes
    old_values = @values

    @capacity *= 2
    @hashes = Pointer(UInt64).malloc(@capacity, 0_u64)
    @values = Pointer(String).malloc(@capacity, "")

    old_capacity.times do |i|
      if old_hashes[i] != 0
        put_on_rehash(old_hashes[i], old_values[i])
      end
    end
  end

  private def hash(str : UInt8*, len : Int) : UInt64
    hasher = Crystal::Hasher.new
    hasher = str.to_slice(len).hash(hasher)
    # hash should be non-zero, so `or` it with high bit
    hasher.result | 0x8000000000000000_u64
  end
end
