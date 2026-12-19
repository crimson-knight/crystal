module Crystal::BoundsSpecs
  # Samples are source expressions. Literal strings always go through inspect.
  struct Samples
    MAX_LENGTH = 65_536_u32

    # Uses the same validated field for inputs and result predicates.
    def initialize(@bound : BoundsAnnotation)
    end

    # Returns values at both inclusive edges, every enum member or a single
    # fixture. Raises Error for unsupported fixtures and oversized examples.
    def accepted : Array(String)
      if values = @bound.list_of_values
        values.map { |value| literal(value) }
      elsif (low = @bound.minimum) && (high = @bound.maximum)
        [example(low), example(high)].uniq
      elsif @bound.element_type
        [example(0_i128)]
      else
        [Samples.default(@bound.value_type)]
      end
    end

    # Samples only representable neighbors, or a nonmember of an enum.
    def refused : Array(String)
      if values = @bound.list_of_values
        return [nonmember(values)].compact
      end
      low = @bound.minimum
      high = @bound.maximum
      outside = [] of String
      if low.is_a?(BoundsAnnotation::IntegerEdge) && high.is_a?(BoundsAnnotation::IntegerEdge)
        first, last = @bound.integer_limits
        outside << example(BoundsAnnotation.previous_integer(low)) if low > first
        outside << example(BoundsAnnotation.next_integer(high)) if high < last
      elsif low.is_a?(Float64) && high.is_a?(Float64)
        before = @bound.previous_float(low)
        after = @bound.next_float(high)
        outside << literal(before) if before.finite?
        outside << literal(after) if after.finite?
      end
      outside
    end

    # Builds the assertion for a result, including its declared nilability.
    def result_check : String
      check = if values = @bound.list_of_values
                "[#{values.join(", ") { |value| literal(value) }}].includes?(result)"
              elsif (low = @bound.minimum) && (high = @bound.maximum)
                if @bound.length?
                  "#{low} <= result.size <= #{high}"
                else
                  "#{literal(low)} <= result <= #{literal(high)}"
                end
              else
                "result.is_a?(#{@bound.value_type})"
              end
      check = "result.nil? || #{check}" if @bound.nullable?
      "(#{check}).should be_true"
    end

    # Chooses a scalar fixture or nil for a required nullable union.
    # Raises Error when the caller must supply a domain-specific value.
    def self.default(type : Type) : String
      return "nil" if type.is_a?(UnionType) && type.nilable?
      case type
      when type.program.nil_type then "nil"
      when type.program.string   then %("x")
      when type.program.bool     then "false"
      when type.program.char     then "'x'"
      when type.program.symbol   then ":x"
      when type.program.int      then "0"
      when IntegerType, FloatType
        "#{type}.new(0)"
      else
        raise Error.new("provide a scalar fixture for #{type}")
      end
    end

    # Chooses the fixture for a required parameter that has no bound: nil
    # when its type accepts nil (Object, Value, a nullable union), otherwise
    # the scalar `default`. Element and bounded fixtures use `default`.
    def self.unbounded_default(type : Type) : String
      return "nil" if type.nilable?
      default(type)
    end

    private def example(value : BoundsAnnotation::Edge) : String
      return literal(value) unless @bound.length?
      if value > MAX_LENGTH
        raise Error.new("generated length #{value} exceeds #{MAX_LENGTH} for '#{@bound.field}'")
      end
      if element = @bound.element_type
        "#{@bound.value_type}.new(#{value}, #{Samples.default(element)})"
      else
        %("é" * #{value})
      end
    end

    private def literal(value : BoundsAnnotation::Scalar) : String
      return value.inspect if value.is_a?(String) || value.is_a?(Bool)
      type = @bound.value_type
      # The lexer checks the literal's width before a constructor can convert it.
      return "#{value}_i128" if type == type.program.int128
      return "#{value}_u128" if type == type.program.uint128
      return "#{value}_u64" if type == type.program.uint64
      if type == type.program.int
        return "#{value}_u128" if value > Int128::MAX
        return "#{value}_i128" if value < Int64::MIN || value > UInt64::MAX
        return "#{value}_u64" if value > Int64::MAX
        return "#{value}_i64" if value < Int32::MIN || value > Int32::MAX
        return value.to_s
      end
      return value.to_s if type == type.program.int32 || type == type.program.float64
      "#{type}.new(#{value})"
    end

    # At most the size of the allowed set plus one distinct candidates.
    private def nonmember(values : Array(BoundsAnnotation::Scalar)) : String?
      allowed = values.to_set
      type = @bound.value_type
      if type == type.program.string
        candidate = ""
        while allowed.includes?(candidate)
          candidate += "x"
        end
        return candidate.inspect
      elsif type.bool_type?
        return "true" unless allowed.includes?(true)
        return "false" unless allowed.includes?(false)
      elsif @bound.integer?
        number, last = @bound.integer_limits
        while allowed.includes?(number)
          return if number == last
          number += 1
        end
        return literal(number)
      else
        value = 0.0
        while allowed.includes?(value)
          value = @bound.next_float(value)
        end
        return literal(value)
      end
      nil
    end
  end
end
