# crystal: strict
# Copies a coordinate on assignment.
struct Position
  def initialize(@column : UInt8)
  end

  # Reads the horizontal coordinate.
  def column : UInt8
    @column
  end

  # Moves one column to the right.
  def advance : Nil
    @column += 1_u8
  end
end

original = Position.new(254_u8)
copy = original
puts copy.column
copy.advance
puts original.column
puts copy.column
