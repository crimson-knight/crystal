# crystal: strict

class Hash(K, V)
  # Creates a new empty `Hash` with a *block* for handling missing keys.
  #
  # ```
  # proc = ->(hash : Hash(String, Int32), key : String) { hash[key] = key.size }
  # hash = Hash(String, Int32).new(proc)
  #
  # hash.size   # => 0
  # hash["foo"] # => 3
  # hash.size   # => 1
  # hash["bar"] = 10
  # hash["bar"] # => 10
  # ```
  #
  # The *initial_capacity* is useful to avoid unnecessary reallocations
  # of the internal buffer in case of growth. If the number of elements
  # a hash will hold is known, the hash should be initialized with that
  # capacity for improved performance. Otherwise, the default is 8.
  # Inputs lower than 8 are ignored.
  def initialize(block : (Hash(K, V), K -> V)? = nil, *, initial_capacity : Int? = nil)
    initial_capacity = (initial_capacity || 0).to_i32

    # Same as the empty hash case
    # (but this constructor is a bit more expensive in terms of code execution).
    if initial_capacity == 0
      @entries = Pointer(Entry(K, V)).null
      @indices = Pointer(UInt8).null
      @indices_size_pow2 = 0
      @indices_bytesize = 1
    else
      # Translate initial capacity to the nearest power of 2, but keep it a minimum of 8.
      if initial_capacity < 8
        initial_entries_size = 8
      elsif initial_capacity > 2**30
        initial_entries_size = Int32::MAX
      else
        initial_entries_size = Math.pw2ceil(initial_capacity)
      end

      # Because we always keep indice_size >= entries_size * 2
      initial_indices_size = initial_entries_size.to_u64 * 2

      @entries = malloc_entries(initial_entries_size)

      # Check if we can avoid allocating the `@indices` buffer for
      # small hashes.
      if initial_indices_size > MAX_INDICES_SIZE_LINEAR_SCAN
        @indices_bytesize = Crystal::HashIndices.indices_bytesize(initial_indices_size)
        @indices = Crystal::HashIndices.malloc_indices(initial_indices_size, @indices_bytesize)
      else
        @indices = Pointer(UInt8).null
        @indices_bytesize = 1
      end

      @indices_size_pow2 = initial_indices_size.bit_length.to_u8 - 1
    end

    @size = 0
    @deleted_count = 0
    @block = block
  end

  # Creates a new empty `Hash` with a *block* that handles missing keys.
  #
  # ```
  # hash = Hash(String, String).new do |hash, key|
  #   "some default value"
  # end
  #
  # hash.size           # => 0
  # hash["foo"] = "bar" # => "bar"
  # hash.size           # => 1
  # hash["baz"]         # => "some default value"
  # hash.size           # => 1
  # hash                # => {"foo" => "bar"}
  # ```
  #
  # WARNING: When the default block is invoked on a missing key, its return
  # value is *not* implicitly stored into the hash under that key. If you want
  # that behaviour, you need to store it explicitly:
  #
  # ```
  # hash = Hash(String, Int32).new do |hash, key|
  #   hash[key] = key.size
  # end
  #
  # hash.size   # => 0
  # hash["foo"] # => 3
  # hash.size   # => 1
  # hash["bar"] = 10
  # hash["bar"] # => 10
  # ```
  #
  # The *initial_capacity* is useful to avoid unnecessary reallocations
  # of the internal buffer in case of growth. If the number of elements
  # a hash will hold is known, the hash should be initialized with that
  # capacity for improved performance. Otherwise, the default is 8.
  # Inputs lower than 8 are ignored.
  def self.new(initial_capacity : Int? = nil, &block : (Hash(K, V), K -> V)) : Hash(K, V)
    new block, initial_capacity: initial_capacity
  end

  # Creates a new empty `Hash` where the *default_value* is returned if a key is missing.
  #
  # ```
  # inventory = Hash(String, Int32).new(0)
  # inventory["socks"] = 3
  # inventory["pickles"] # => 0
  # ```
  #
  # WARNING: When the default value gets returned on a missing key, it is *not*
  # stored into the hash under that key. If you want that behaviour, please use
  # the overload with a block.
  #
  # WARNING: The default value is returned as-is. It gets neither duplicated nor
  # cloned. For types with reference semantics this means it will be exactly the
  # *same* object every time.
  #
  # ```
  # hash = Hash(String, Array(Int32)).new([1])
  # hash["a"][0] = 2
  # hash["b"] # => [2]
  # ```
  #
  # * `.new(&block : (Hash(K, V), K -> V))` is an alternative with a block that
  #   can return a different default value for each invocation.
  #
  # The *initial_capacity* is useful to avoid unnecessary reallocations
  # of the internal buffer in case of growth. If the number of elements
  # a hash will hold is known, the hash should be initialized with that
  # capacity for improved performance. Otherwise, the default is 8.
  # Inputs lower than 8 are ignored.
  def self.new(default_value : V, initial_capacity : Int? = nil) : Hash(K, V)
    new(initial_capacity: initial_capacity) { default_value }
  end

  # Initializes a `dup` copy from the contents of `other`.
  protected def initialize_dup(other : Hash(K, V)) : Pointer(UInt8)?
    initialize_compare_by_identity(other)
    initialize_default_block(other)

    return if other.empty?

    initialize_dup_entries(other)
    initialize_copy_non_entries_vars(other)
  end

  # Initializes a `clone` copy from the contents of `other`.
  protected def initialize_clone(other : Hash(K, V)) : Pointer(UInt8)?
    initialize_compare_by_identity(other)
    initialize_default_block(other)

    return if other.empty?

    initialize_clone_entries(other)
    initialize_copy_non_entries_vars(other)
  end

  private def initialize_compare_by_identity(other : Hash(K, V)) : Nil
    compare_by_identity if other.compare_by_identity?
  end

  private def initialize_default_block(other : Hash(K, V)) : Nil
    @block = other.@block
  end

  # Initializes `@entries` for a dup copy.
  # Here we only need to duplicate the buffer.
  private def initialize_dup_entries(other : Hash(K, V)) : Nil
    return if other.@entries.null?

    @entries = malloc_entries(other.entries_capacity)

    # Note that we only need to copy `entries_size` which
    # are the effective entries in use.
    @entries.copy_from(other.@entries, other.entries_size)
  end

  # Initializes `@entries` for a clone copy.
  # Here we need to copy entries while cloning their values.
  private def initialize_clone_entries(other : Hash(K, V)) : Nil
    return if other.@entries.null?

    @entries = malloc_entries(other.entries_capacity)

    other.each_entry_with_index do |entry, index|
      set_entry(index, entry.clone)
    end
  end

  # Initializes all variables other than `@entries` and `@block` for a copy.
  private def initialize_copy_non_entries_vars(other : Hash(K, V)) : Pointer(UInt8)?
    @indices_bytesize = other.@indices_bytesize
    @first = other.@first
    @size = other.@size
    @deleted_count = other.@deleted_count
    @indices_size_pow2 = other.@indices_size_pow2

    unless other.@indices.null?
      @indices = Crystal::HashIndices.copy_indices(other.@indices, other.indices_size, @indices_bytesize)
    end
  end

  # Zips two arrays into a `Hash`, taking keys from *ary1* and values from *ary2*.
  #
  # ```
  # Hash.zip(["key1", "key2", "key3"], ["value1", "value2", "value3"])
  # # => {"key1" => "value1", "key2" => "value2", "key3" => "value3"}
  # ```
  def self.zip(ary1 : Array(K), ary2 : Array(V)) : Hash(K, V)
    hash = Hash(K, V).new(initial_capacity: ary1.size)
    ary1.each_with_index do |key, i|
      hash[key] = ary2[i]
    end
    hash
  end

  # Duplicates a `Hash`.
  #
  # ```
  # hash_a = {"foo" => "bar"}
  # hash_b = hash_a.dup
  # hash_b.merge!({"baz" => "qux"})
  # hash_a # => {"foo" => "bar"}
  # ```
  @[Override]
  def dup : Hash(K, V)
    hash = Hash(K, V).new
    hash.initialize_dup(self)
    hash
  end

  # Returns an `Array` of `Tuple(K, V)` with key and values belonging to this Hash.
  #
  # ```
  # h = {1 => 'a', 2 => 'b', 3 => 'c'}
  # h.to_a # => [{1, 'a'}, {2, 'b'}, {3, 'c'}]
  # ```
  #
  # The order of the array follows the order the keys were inserted in the Hash.
  @[Override]
  def to_a : Array({K, V})
    super
  end

  # Returns `self`.
  @[Override]
  def to_h : self
    self
  end

  # Inverts keys and values. If there are duplicated values, the last key becomes the new value.
  #
  # ```
  # {"foo" => "bar"}.invert                 # => {"bar" => "foo"}
  # {"foo" => "bar", "baz" => "bar"}.invert # => {"bar" => "baz"}
  # ```
  def invert : Hash(V, K)
    hash = Hash(V, K).new(initial_capacity: @size)
    self.each do |k, v|
      hash[v] = k
    end
    hash
  end
end
