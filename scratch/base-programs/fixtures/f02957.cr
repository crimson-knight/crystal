struct Time2
  def initialize(@seconds : Int64)
    @nanoseconds = uninitialized UInt32[3]
  end

  def <(other : Time2) : Bool
    @seconds < other.@seconds
  end
end

class Constraints::Range
  def initialize(@min : Int128 | Time2 | Nil)
  end
end

def validate(value : Time2, constraint) : Bool
  min = constraint.@min
  if min.is_a?(Time2?)
    if min
      if value < min
        return false
      end
    end
  end
  true
end

value = Time2.new(123)
constraint = Constraints::Range.new(Time2.new(45))
validate(value, constraint)
