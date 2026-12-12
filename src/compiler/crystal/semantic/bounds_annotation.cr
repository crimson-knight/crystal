module Crystal
  class Program
    # Declarations to check after the top-level pass has resolved aliases.
    getter list_of_bounded_methods = [] of Def
  end

  # One checked field of @[Bounds]. The integer domain of Int spans both
  # Int128::MIN and UInt128::MAX. Floats would lose integer neighbors.
  struct BoundsAnnotation
    alias IntegerEdge = Int128 | UInt128
    alias Edge = IntegerEdge | Float64
    alias Scalar = Edge | String | Bool

    getter field : String
    getter value_type : Type
    getter? nullable : Bool
    getter minimum : Edge?
    getter maximum : Edge?
    getter list_of_values : Array(Scalar)?
    getter element_type : Type?
    getter rejection_message : String

    # Resolves all constraints on a method. Raises TypeException for
    # duplicate, untyped, unknown or incompatible fields.
    def self.from(method : Def, program : Program) : Hash(String, self)
      by_field = {} of String => BoundsAnnotation
      method.annotations(program.bounds_annotation).try &.each do |ann|
        fields = ann.named_args
        unless ann.args.empty? && fields && !fields.empty?
          ann.raise "@[Bounds] expects named limits, for example @[Bounds(count: 1..100)]"
        end
        fields.each do |pair|
          key = pair.name
          pair.raise "duplicate bound for '#{key}'" if by_field.has_key?(key)
          restriction = if key == "returns"
                          method.return_type
                        else
                          argument = method.args.find { |arg| arg.name == key }
                          pair.raise "unknown @[Bounds] parameter '#{key}' on '#{method.name}'" unless argument
                          argument.restriction
                        end
          pair.raise "@[Bounds] requires an explicit type for '#{key}'" unless restriction
          type = method.owner.instance_type.lookup_type(restriction, allow_typeof: false)
          by_field[key] = new(key, type.remove_alias, pair.value)
        end
      end
      by_field
    end

    # Validates a literal rule and normalizes exclusive ends to inclusive ones.
    def initialize(@field : String, type : Type, rule : ASTNode)
      @rejection_message = "Invalid #{@field}"
      if rule.is_a?(TupleLiteral)
        rule.raise "a rejection message only applies to parameters" if @field == "returns"
        parts = rule.elements
        message = parts.last?
        unless parts.size == 2 && (parts.first.is_a?(RangeLiteral) || parts.first.is_a?(ArrayLiteral)) &&
               message.is_a?(StringLiteral) && !message.value.blank?
          rule.raise "expected a range or list and a nonempty rejection message for '#{@field}'"
        end
        @rejection_message = message.value
        rule = parts.first
      end
      @nullable = type.nilable?
      if type.is_a?(UnionType)
        members = type.union_types
        if members.size == 2 && members.any?(&.nil_type?)
          type = members.first.nil_type? ? members.last : members.first
        elsif !rule.is_a?(SymbolLiteral)
          rule.raise "@[Bounds] expects a single type with optional Nil for '#{@field}'"
        end
      end
      @value_type = type.devirtualize
      if (array = @value_type.as?(GenericClassInstanceType)) && array.generic_type == type.program.array
        @element_type = array.type_vars.values.first.type.remove_alias.devirtualize
      end

      case rule
      when RangeLiteral
        first = endpoint(rule.from)
        last = endpoint(rule.to)
        if rule.exclusive?
          if last.is_a?(IntegerEdge)
            rule.raise "empty range for '#{@field}'" if last <= first
            last = BoundsAnnotation.previous_integer(last)
          else
            last = previous_float(last)
          end
        end
        rule.raise "empty range for '#{@field}'" if first > last
        @minimum = first
        @maximum = last
      when ArrayLiteral
        if rule.elements.empty? || rule.of || rule.name || @element_type
          rule.raise "@[Bounds] expects a nonempty list of scalar literals for '#{@field}'"
        end
        values = rule.elements.map { |element| scalar(element) }
        rule.raise "duplicate allowed value for '#{@field}'" unless values.uniq.size == values.size
        @list_of_values = values
      when SymbolLiteral
        expected = @nullable ? "nilable" : "non_nil"
        rule.raise "'#{@field}' is :#{expected} according to its type" unless rule.value == expected
      else
        rule.raise "@[Bounds] expects a range, allowed values, :nilable or :non_nil for '#{@field}'"
      end
    end

    # Whether a range measures characters or array items.
    def length? : Bool
      @value_type == @value_type.program.string || !@element_type.nil?
    end

    # Whether the field is a concrete integer or abstract Int.
    def integer? : Bool
      @value_type.is_a?(IntegerType) || @value_type == @value_type.program.int
    end

    # Returns the inclusive representable domain of an integer or length.
    def integer_limits : Tuple(Int128, IntegerEdge)
      return {0_i128, Int32::MAX.to_i128} if length?
      if integer = @value_type.as?(IntegerType)
        return {0_i128, UInt128::MAX} if integer == @value_type.program.uint128
        low, high = integer.range
        return {low.to_i128, high.to_i128}
      end
      {Int128::MIN, UInt128::MAX}
    end

    # Steps down from an edge above the domain minimum. Canonicalizes the
    # first unsigned-only value's predecessor for comparisons and emission.
    def self.previous_integer(value : IntegerEdge) : IntegerEdge
      return -1_i128 if value == 0
      return Int128::MAX if value == Int128::MAX.to_u128 + 1_u128
      value - 1
    end

    # Steps up from an edge below the domain maximum, widening at Int128::MAX.
    def self.next_integer(value : IntegerEdge) : IntegerEdge
      return Int128::MAX.to_u128 + 1_u128 if value == Int128::MAX
      value + 1
    end

    # Returns the predecessor at the field's declared precision.
    def previous_float(value : Float64) : Float64
      @value_type == @value_type.program.float32 ? value.to_f32.prev_float.to_f64 : value.prev_float
    end

    # Returns the successor at the field's declared precision.
    def next_float(value : Float64) : Float64
      @value_type == @value_type.program.float32 ? value.to_f32.next_float.to_f64 : value.next_float
    end

    private def endpoint(node : ASTNode) : Edge
      if length? || integer?
        unless node.is_a?(NumberLiteral) && (node.kind.signed_int? || node.kind.unsigned_int?)
          node.raise "expected an integer for '#{@field}'"
        end
        number = node.value.to_i128? || node.value.to_u128?
        low, high = integer_limits
        unless number && low <= number <= high
          node.raise "limit for '#{@field}' is outside #{low}..#{high}"
        end
        number
      elsif @value_type.is_a?(FloatType) && node.is_a?(NumberLiteral)
        value = @value_type == @value_type.program.float32 ? node.value.to_f32?.try(&.to_f64) : node.value.to_f64?
        node.raise "expected a finite limit for '#{@field}'" unless value && value.finite?
        value
      else
        node.raise "expected a numeric range or length for '#{@field}' (#{@value_type})"
      end
    end

    private def scalar(node : ASTNode) : Scalar
      if node.is_a?(StringLiteral) && @value_type == @value_type.program.string
        node.value
      elsif node.is_a?(BoolLiteral) && @value_type.bool_type?
        node.value
      elsif integer? || @value_type.is_a?(FloatType)
        endpoint(node)
      else
        node.raise "expected a #{@value_type} literal for '#{@field}'"
      end
    end
  end
end
