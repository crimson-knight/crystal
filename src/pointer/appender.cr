# crystal: strict

struct Pointer(T)
  # Unsafe wrapper around a `Pointer` that allows to write values to
  # it while advancing the location and keeping track of how many elements
  # were written.
  #
  # See also: `Pointer#appender`.
  struct Appender(T)
    def initialize(@pointer : Pointer(T))
      @start = @pointer
    end

    def <<(value : T) : Pointer(T)
      @pointer.value = value
      @pointer += 1
    end

    def size : Int64
      @pointer - @start
    end

    def pointer : Pointer(T)
      @pointer
    end

    # Creates a slice pointing at the values appended by this instance.
    #
    # ```
    # slice = Slice(Int32).new(5)
    # appender = slice.to_unsafe.appender
    # appender << 1
    # appender << 2
    # appender << 3
    # appender.to_slice # => Slice[1, 2, 3]
    # ```
    def to_slice : Slice(T)
      @start.to_slice(size)
    end
  end

  # Returns a `Pointer::Appender` for this pointer.
  def appender : Pointer::Appender(T)
    Pointer::Appender.new(self)
  end
end
