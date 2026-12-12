# crystal: strict

class Hash(K, V)
  # Tries to resize the hash table in the condition that there are
  # no more available entries to add.
  # Might not result in a resize if there are many entries marked as
  # deleted. In that case the entries table is simply compacted.
  # However, in case of a resize deleted entries are also compacted.
  private def resize : Nil
    # Only do an actual resize (grow `@entries` buffer) if we don't
    # have many deleted elements.
    if @deleted_count < @size
      # First grow `@entries`
      realloc_entries(indices_size)
      double_indices_size

      # If we didn't have `@indices` and we still don't have 16 entries
      # we keep doing linear scans (not using `@indices`)
      if @indices.null? && indices_size <= MAX_INDICES_SIZE_LINEAR_SCAN
        return
      end

      # Otherwise, we must either start using `@indices`
      # or grow the ones we had.
      size = indices_size.to_u64
      @indices_bytesize = Crystal::HashIndices.indices_bytesize(size)
      @indices = Crystal::HashIndices.resize(@indices, size, @indices_bytesize)
    end

    do_compaction
  end

  # Compacts `@entries` (only keeps non-deleted ones) and rebuilds `@indices.`
  # If `rehash` is `true` then hash values inside each `Entry` will be recomputed.
  private def do_compaction(rehash : Bool = false) : Nil
    # `@indices` might still be null if we are compacting in the case where
    # we are still doing a linear scan (and we had many deleted elements)
    if @indices.null?
      has_indices = false
    else
      # If we do have indices we must clear them because we'll rebuild
      # them from scratch
      has_indices = true
      Crystal::HashIndices.clear_indices(@indices, indices_size, @indices_bytesize)
    end

    # Here we traverse the `@entries` and compute their new index in `@indices`
    # while moving non-deleted entries to the beginning (compaction).
    new_entry_index = 0
    each_entry_with_index do |entry, entry_index|
      if rehash
        # When rehashing we always have to copy the entry
        entry_hash = key_hash(entry.key)
        set_entry(new_entry_index, Entry(K, V).new(entry_hash, entry.key, entry.value))
      else
        # First we move the entry to its new index (if we need to do that)
        entry_hash = entry.hash
        set_entry(new_entry_index, entry) if entry_index != new_entry_index
      end

      if has_indices
        # Then we try to find an empty index slot
        # (we should find one now that we have more space)
        index = fit_in_indices(entry_hash)
        until Crystal::HashIndices.get_index(@indices, @indices_bytesize, index) == -1
          index = next_index(index)
        end
        Crystal::HashIndices.set_index(@indices, @indices_bytesize, index, new_entry_index)
      end

      new_entry_index += 1
    end

    # Reset offset to first non-deleted entry
    @first = 0

    # We have to mark entries starting from the final new index
    # as deleted so the GC can collect them.
    entries_to_clear = entries_size - new_entry_index
    if entries_to_clear > 0
      (entries + new_entry_index).clear(entries_to_clear)
    end

    # Both resize and rehash now have a dense prefix of live entries.
    @deleted_count = 0
  end

  # After this it's 1 << 28, and with entries being Int32
  # (4 bytes) it's 1 << 30 of actual bytesize and the
  # next value would be 1 << 31 which overflows `Int32`.
  private MAXIMUM_INDICES_SIZE = 1 << 28

  # Doubles the value of `@indices_size` but first checks
  # whether the maximum hash size is reached.
  private def double_indices_size : Nil
    if indices_size == MAXIMUM_INDICES_SIZE
      raise "Maximum Hash size reached"
    end

    @indices_size_pow2 += 1
  end

  # Implementation of clearing the hash table.
  private def clear_impl : Nil
    # We _could_ set all buffers to null and start like in the
    # empty case.
    # However, it might happen that a user calls clear and then inserts
    # elements in a loop. In that case each insert after clear will cause
    # a new memory allocation and that's not good.
    # Just clearing the buffers might retain some memory but it
    # avoids a possible constant reallocation (which is slower).
    clear_entries unless @entries.null?
    Crystal::HashIndices.clear_indices(@indices, indices_size, @indices_bytesize) unless @indices.null?
    @size = 0
    @deleted_count = 0
    @first = 0
  end

  # Marks `@indices` at `index` as empty. Might also adjust subsequent index
  # slots to ensure empty indices never appear before the natural position of
  # any used index, in case of previous hash collisions.
  private def delete_index(index : Int32) : Nil
    # https://en.wikipedia.org/w/index.php?title=Open_addressing&oldid=1188919190#Example_pseudocode
    i = index
    Crystal::HashIndices.set_index(@indices, @indices_bytesize, i, -1)

    j = i
    while true
      j = next_index(j)
      entry_index = Crystal::HashIndices.get_index(@indices, @indices_bytesize, j)
      break if entry_index == -1

      entry = get_entry(entry_index)
      k = fit_in_indices(entry.hash)

      if i <= j
        next if i < k && k <= j
      else
        next if k <= j || i < k
      end

      Crystal::HashIndices.set_index(@indices, @indices_bytesize, i, entry_index)
      Crystal::HashIndices.set_index(@indices, @indices_bytesize, j, -1)
      i = j
    end
  end

  # Returns the capacity of `@indices`.
  protected def indices_size : Int32
    1 << @indices_size_pow2
  end

  # Returns the entry in `@entries` at `index`.
  private def get_entry(index : Int32) : Entry(K, V)
    @entries[index]
  end

  # Sets the entry in `@entries` at `index`.
  private def set_entry(index : Int32, value : Entry(K, V)) : Nil
    @entries[index] = value
  end

  # Returns the index into `@indices` for an existing *entry_index* into
  # `@entries`.
  private def index_for_entry_index(entry_index : Int32) : Int32
    index = fit_in_indices(get_entry(entry_index).hash)
    until Crystal::HashIndices.get_index(@indices, @indices_bytesize, index) == entry_index
      index = next_index(index)
    end
    index
  end

  # Adds an entry at the end and also increments this hash's size.
  private def add_entry_and_increment_size(hash : UInt32, key : K, value : V) : Nil
    set_entry(entries_size, Entry(K, V).new(hash, key, value))
    @size += 1
  end

  # Marks an entry in `@entries` at `index` as deleted
  # *without* modifying any counters (`@size` and `@deleted_count`).
  private def delete_entry(index : Int32) : Nil
    # sets `Entry#@hash` to 0 and removes stale references to key and value
    (@entries + index).clear
  end

  # Marks an entry in `@entries` at `index` as deleted
  # and updates the `@size` and `@deleted_count` counters.
  private def delete_entry_and_update_counts(index : Int32) : Nil
    delete_entry(index)
    @size -= 1
    @deleted_count += 1

    # If we are deleting the first entry there are some
    # more optimizations we can do
    return if index != @first

    # If the Hash is now empty then the first effective
    # entry starts right after all the deleted ones.
    if @size == 0
      @first = @deleted_count
    else
      # Otherwise, we bump `@first` and keep bumping it
      # until we find a non-deleted entry. It's guaranteed
      # that this loop will end because `@size != 0` so
      # there will be a non-deleted entry.
      # It's better to skip the deleted entries once here
      # and not every next time someone accesses the Hash.
      # With this we also keep the invariant that `@first`
      # always points to the first non-deleted entry.
      @first += 1
      while @entries[@first].deleted?
        @first += 1
      end
    end
  end

  # Returns true if there's no place for new entries without doing a resize.
  private def entries_full? : Bool
    entries_size == entries_capacity
  end

  # Allocates `size` number of entries for `@entries`.
  private def malloc_entries(size : Int32) : Pointer(Entry(K, V))
    Pointer(Entry(K, V)).malloc(size)
  end

  private def realloc_entries(size : Int32) : Pointer(Entry(K, V))
    @entries = @entries.realloc(size)
  end

  # Marks all existing entries as deleted
  private def clear_entries : Nil
    @entries.clear(entries_capacity)
  end

  # Computes the next index in `@indices`, needed when an index is not empty.
  private def next_index(index : Int32) : Int32
    fit_in_indices((index + 1).to_u32)
  end

  # Fits a value inside the range of `@indices`
  private def fit_in_indices(value : UInt32) : Int32
    # We avoid doing modulo (`%` or `remainder`) because it's much
    # slower than `<<` + `-` + `&`.
    # For example if `@indices_size_pow2` is 8 then `indices_size`
    # will be 256 (1 << 8) and the mask we use is 0xFF, which is 256 - 1.
    (value & ((1_u32 << @indices_size_pow2) - 1)).to_i32!
  end

  # Returns the first `Entry` or `nil` if non exists.
  private def first_entry? : Entry(K, V)?
    # We always make sure that `@first` points to the first
    # non-deleted entry, so `@entries[@first]` is guaranteed
    # to be non-deleted.
    @size == 0 ? nil : @entries[@first]
  end

  # Returns the first `Entry` or `nil` if non exists.
  private def last_entry? : Entry(K, V)?
    return nil if @size == 0

    (entries_size - 1).downto(@first).each do |i|
      entry = get_entry(i)
      return entry unless entry.deleted?
    end

    # Might happen if the Hash is modified concurrently
    nil
  end

  protected getter entries

  # Returns the total number of existing entries, including
  # deleted and non-deleted ones.
  protected def entries_size : Int32
    @size + @deleted_count
  end

  # Returns the capacity of `@entries`.
  protected def entries_capacity : Int32
    indices_size // 2
  end

  # :nodoc:
  struct Entry(K, V)
    getter key, value, hash

    def initialize(@hash : UInt32, @key : K, @value : V)
    end

    def deleted? : Bool
      @hash == 0_u32
    end

    def clone : Entry(K, V)
      Entry(K, V).new(hash, key, value.clone)
    end
  end
end

# :nodoc:
# Buckets hold one-based entry indices, independent of the key and value types.
# Keep these operations outside Hash(K, V) so all specializations share them.
module Crystal::HashIndices
  # The entry capacity is half the bucket count, and zero means empty.
  def self.indices_bytesize(size : UInt64) : Int8
    case
    when size <= 256
      1_i8
    when size <= 65_536
      2_i8
    else
      4_i8
    end
  end

  def self.malloc_indices(size : UInt64, width : Int8) : UInt8*
    Pointer(UInt8).malloc(size * width)
  end

  def self.resize(indices : UInt8*, size : UInt64, width : Int8) : UInt8*
    if indices.null?
      malloc_indices(size, width)
    else
      indices.realloc(size * width)
    end
  end

  def self.copy_indices(indices : UInt8*, size : Int32, width : Int8) : UInt8*
    copy = malloc_indices(size.to_u64, width)
    copy.copy_from(indices, size.to_u64 * width)
    copy
  end

  def self.clear_indices(indices : UInt8*, size : Int32, width : Int8) : Nil
    indices.clear(size.to_u64 * width)
  end

  # Returns the entry index, or -1 for an empty bucket.
  @[AlwaysInline]
  def self.get_index(indices : UInt8*, width : Int8, index : Int32) : Int32
    value = case width
            when 1
              indices[index].to_i32!
            when 2
              indices.as(UInt16*)[index].to_i32!
            else
              indices.as(UInt32*)[index].to_i32!
            end
    value - 1
  end

  @[AlwaysInline]
  def self.set_index(indices : UInt8*, width : Int8, index : Int32, value : Int32) : Nil
    value += 1
    case width
    when 1
      indices[index] = value.to_u8!
    when 2
      indices.as(UInt16*)[index] = value.to_u16!
    else
      indices.as(UInt32*)[index] = value.to_u32!
    end
  end
end
