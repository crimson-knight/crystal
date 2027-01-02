# Ordinary typing keeps the assignment result as narrow as the caller's
# expression even when the array stores a wider union.
module ArrayAssignment(T)
  # Replaces an existing element and returns the supplied value.
  def []=(index : UInt32, value : T) : T
    raise IndexError.new("Index out of bounds") if index >= @size
    @buffer[index] = value
    value
  end
end
