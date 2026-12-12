# crystal: strict

module Float::FastFloat
  struct Stackvec(Size)
    @[Override]
    def unsafe_fetch(index : Int) : Limb
      @data.to_unsafe[index]
    end

    def unsafe_put(index : Int, value : Limb) : Limb
      @data.to_unsafe[index] = value
    end

    @[Override]
    def size : Int32
      @length.to_i32!
    end

    def to_unsafe : Limb*
      @data.to_unsafe
    end

    def to_slice : LimbSpan
      LimbSpan.new(@data.to_unsafe, @length)
    end

    def initialize
    end

    # create stack vector from existing limb span.
    def initialize(s : LimbSpan)
      try_extend(s)
    end

    # index from the end of the container
    def rindex(index : Int) : Limb
      rindex = @length &- index &- 1
      @data.to_unsafe[rindex]
    end

    # set the length, without bounds checking.
    def size=(@length : UInt16) : UInt16
      length
    end

    def capacity : Int32
      Size.to_i32!
    end

    # append item to vector, without bounds checking.
    def push_unchecked(value : Limb) : Nil
      @data.to_unsafe[@length] = value
      @length &+= 1
    end

    # append item to vector, returning if item was added
    def try_push(value : Limb) : Bool
      if size < capacity
        push_unchecked(value)
        true
      else
        false
      end
    end

    # add items to the vector, from a span, without bounds checking
    def extend_unchecked(s : LimbSpan) : Nil
      ptr = @data.to_unsafe + @length
      s.to_unsafe.copy_to(ptr, s.size)
      @length &+= s.size
    end

    # try to add items to the vector, returning if items were added
    def try_extend(s : LimbSpan) : Bool
      if size &+ s.size <= capacity
        extend_unchecked(s)
        true
      else
        false
      end
    end

    # resize the vector, without bounds checking
    # if the new size is longer than the vector, assign value to each
    # appended item.
    def resize_unchecked(new_len : UInt16, value : Limb) : Nil
      if new_len > @length
        count = new_len &- @length
        first = @data.to_unsafe + @length
        count.times { |i| first[i] = value }
        @length = new_len
      else
        @length = new_len
      end
    end

    # try to resize the vector, returning if the vector was resized.
    def try_resize(new_len : UInt16, value : Limb) : Bool
      if new_len > capacity
        false
      else
        resize_unchecked(new_len, value)
        true
      end
    end

    # check if any limbs are non-zero after the given index.
    # this needs to be done in reverse order, since the index
    # is relative to the most significant limbs.
    def nonzero?(index : Int) : Bool
      while index < size
        if rindex(index) != 0
          return true
        end
        index &+= 1
      end
      false
    end

    # normalize the big integer, so most-significant zero limbs are removed.
    def normalize : Nil
      while @length > 0 && rindex(0) == 0
        @length &-= 1
      end
    end
  end
end
