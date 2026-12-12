module Crystal
  class Program
    getter list_of_bounded_methods = [] of Def
  end

  # One checked field of @[Bounds]. Keep integer arithmetic exact, including
  # the neighbors of Int64::MIN and UInt64::MAX. Never evaluate expressions.
  struct BoundsAnnotation
    alias Edge = Int128 | Float64
    alias Scalar = Edge | String | Bool

    getter field : String
    getter value_type : Type
    getter? nullable : Bool
    getter minimum : Edge?
    getter maximum : Edge?
    getter list_of_values : Array(Scalar)?
    getter element_type : Type?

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

    def initialize(@field : String, type : Type, rule : ASTNode)
      @nullable = false
      if type.is_a?(UnionType)
        members = type.union_types
        unless members.size == 2 && members.any?(&.nil_type?)
          rule.raise "@[Bounds] expects a single type with optional Nil for '#{@field}'"
        end
        @nullable = true
        type = members.first.nil_type? ? members.last : members.first
      end
      @value_type = type.devirtualize
      if @value_type.is_a?(GenericClassInstanceType) && @value_type.generic_type == type.program.array
        array = @value_type.as?(GenericClassInstanceType)
        @element_type = array.try(&.type_vars.values.first.type.devirtualize)
      end

      case rule
      when RangeLiteral
        first = endpoint(rule.from)
        last = endpoint(rule.to)
        if rule.exclusive?
          if last.is_a?(Int128)
            rule.raise "empty range for '#{@field}'" if last <= first
            last -= 1
          else
            last = previous_float(last)
          end
        end
        rule.raise "empty range for '#{@field}'" if first > last
        @minimum = first
        @maximum = last
      when ArrayLiteral
        if rule.elements.empty? || rule.of || rule.name || length?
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

    def length? : Bool
      @value_type == @value_type.program.string || !@element_type.nil?
    end

    def integer? : Bool
      @value_type.is_a?(IntegerType) || @value_type == @value_type.program.int
    end

    def integer_limits : Tuple(Int128, Int128)
      return {0_i128, Int32::MAX.to_i128} if length?
      if integer = @value_type.as?(IntegerType)
        low, high = integer.range
        return {low.to_i128, high.to_i128}
      end
      {Int64::MIN.to_i128, Int64::MAX.to_i128}
    end

    def previous_float(value : Float64) : Float64
      @value_type == @value_type.program.float32 ? value.to_f32.prev_float.to_f64 : value.prev_float
    end

    def next_float(value : Float64) : Float64
      @value_type == @value_type.program.float32 ? value.to_f32.next_float.to_f64 : value.next_float
    end

    private def endpoint(node : ASTNode) : Edge
      if length? || integer?
        unless node.is_a?(NumberLiteral) && (node.kind.signed_int? || node.kind.unsigned_int?)
          node.raise "expected an integer for '#{@field}'"
        end
        if @value_type == @value_type.program.uint128
          node.raise "@[Bounds] supports unsigned integer limits through UInt64"
        end
        number = node.value.to_i128?
        low, high = integer_limits
        unless number && low <= number <= high
          node.raise "limit for '#{@field}' is outside #{low}..#{high}"
        end
        number
      elsif @value_type.is_a?(FloatType) && node.is_a?(NumberLiteral)
        value = @value_type == @value_type.program.float32 ? node.value.to_f32.to_f64 : node.value.to_f64
        node.raise "expected a finite limit for '#{@field}'" unless value.finite?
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
