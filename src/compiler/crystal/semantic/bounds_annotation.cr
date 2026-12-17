require "./bounds_annotation/constant_value"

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
    # The constant named at each end, as written (`MAX_PORT`, `UInt16::MAX`).
    getter minimum_name : String?
    getter maximum_name : String?
    # The declared end of an exclusive range that ends in a named constant;
    # `maximum` holds the last value inside it.
    getter excluded_maximum : Edge?
    # The constant each allowed value names, or nil for a literal.
    getter list_of_value_names : Array(String?)?
    # The class the method raises for a refused value; nil means ArgumentError.
    getter exception_class : NonGenericClassType?
    # The rejection message as written, `%{value}` included.
    getter rejection_message : String
    # The message split at each `%{value}`, with `%%` read as `%`.
    getter list_of_message_parts : Array(String)
    # Whether the declaration names an exception class or a message.
    getter? declares_rejection : Bool = false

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
          scope = method.owner.instance_type
          type = scope.lookup_type(restriction, allow_typeof: false)
          by_field[key] = new(key, type.remove_alias, pair.value, scope)
        end
      end
      by_field
    end

    # Validates a rule and normalizes exclusive ends to inclusive ones.
    # Constants and exception classes are looked up from *scope*, the type
    # that owns the method.
    def initialize(@field : String, type : Type, rule : ASTNode, scope : Type)
      @rejection_message = "Invalid #{@field}"
      @list_of_message_parts = [@rejection_message]
      contract = rule.as?(TupleLiteral)
      if contract && @field == "returns"
        contract.raise "an exception class or rejection message only applies to parameters"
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
      rule = read_rejection(contract, scope) if contract

      case rule
      when RangeLiteral
        first = endpoint(rule.from, scope)
        last = endpoint(rule.to, scope)
        @minimum_name = name_of(rule.from)
        @maximum_name = name_of(rule.to)
        if rule.exclusive?
          @excluded_maximum = last if @maximum_name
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
        values = rule.elements.map { |element| scalar(element, scope) }
        rule.raise "duplicate allowed value for '#{@field}'" unless values.uniq.size == values.size
        @list_of_values = values
        @list_of_value_names = rule.elements.map { |element| name_of(element) }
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

    private def endpoint(node : ASTNode, scope : Type) : Edge
      return named_endpoint(node, scope) if node.is_a?(Path)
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

    # Converts the number a constant holds to the field's terms, checking it
    # against the field's domain like a literal.
    private def named_endpoint(path : Path, scope : Type) : Edge
      if length? || integer?
        value = ConstantValue.new(@field).evaluate(path, scope)
        unless value.is_a?(Int::Primitive)
          path.raise "constant #{path} is a #{value.class}; expected an integer for '#{@field}'"
        end
        # Only UInt128 holds values above Int128::MAX.
        number = value.is_a?(UInt128) && value > Int128::MAX ? value : value.to_i128
        low, high = integer_limits
        unless low <= number <= high
          path.raise "limit #{path} = #{number} for '#{@field}' is outside #{low}..#{high}"
        end
        number
      elsif @value_type.is_a?(FloatType)
        value = ConstantValue.new(@field).evaluate(path, scope).to_f64
        value = value.to_f32!.to_f64 if @value_type == @value_type.program.float32
        path.raise "expected a finite limit for '#{@field}'" unless value.finite?
        value
      else
        path.raise "expected a numeric range or length for '#{@field}' (#{@value_type})"
      end
    end

    private def name_of(node : ASTNode) : String?
      node.to_s if node.is_a?(Path)
    end

    # Reads `{limit, "message"}`, `{limit, ExceptionClass}` or
    # `{limit, ExceptionClass, "message"}` and returns the limit.
    private def read_rejection(contract : TupleLiteral, scope : Type) : ASTNode
      parts = contract.elements
      limit = parts.first
      second = parts[1]?
      class_name = second if parts.size == 3 || second.is_a?(Path)
      message = parts.size == 3 ? parts[2] : (second unless class_name)
      unless parts.size.in?(2, 3) && (limit.is_a?(RangeLiteral) || limit.is_a?(ArrayLiteral)) &&
             (class_name.nil? || class_name.is_a?(Path)) &&
             (message.nil? || (message.is_a?(StringLiteral) && !message.value.blank?))
        contract.raise %(expected {limit, "message"}, {limit, ExceptionClass} or {limit, ExceptionClass, "message"} for '#{@field}')
      end
      @exception_class = exception_class(class_name, scope) if class_name.is_a?(Path)
      if message.is_a?(StringLiteral)
        @rejection_message = message.value
        @list_of_message_parts = message_parts(message)
      end
      @declares_rejection = true
      limit
    end

    # Resolves *path* to Exception or a non-generic subclass of it.
    private def exception_class(path : Path, scope : Type) : NonGenericClassType
      target = scope.lookup_path(path)
      case target
      when Const
        path.raise "expected an Exception class for '#{@field}', got constant #{path}"
      when Type
        type = target.remove_alias
        exception = type.program.exception
        descends = type == exception || type.ancestors.includes?(exception)
        return type if descends && type.is_a?(NonGenericClassType)
        # A generic class (Box(T)) or one instance of it (Box(Int32)).
        path.raise "expected a non-generic Exception class for '#{@field}', got #{type}" if descends
        path.raise "expected an Exception class for '#{@field}', got #{type}"
      when Nil
        path.raise "undefined constant #{path} for '#{@field}'"
      else
        path.raise "expected an Exception class for '#{@field}', got #{target}"
      end
    end

    # Splits *message* at each `%{value}` and reads `%%` as `%`, following
    # `String#%` named substitution with the single name `value`.
    private def message_parts(message : StringLiteral) : Array(String)
      text = message.value
      list_of_parts = [] of String
      part = String::Builder.new
      position = 0
      while percent = text.byte_index('%', position)
        part << text.byte_slice(position, percent - position)
        after = percent + 1
        # Assigned on every pass: a trailing % has no following character.
        following = after < text.bytesize ? Char::Reader.new(text, pos: after).current_char : nil
        if following == '%'
          part << '%'
          position = after + 1
        elsif following == '{' && (close = text.byte_index('}', after))
          name = text.byte_slice(after + 1, close - after - 1)
          unless name == "value"
            message.raise "unknown placeholder %{#{name}} in the rejection message for '#{@field}'; the only placeholder is %{value}"
          end
          list_of_parts << part.to_s
          part = String::Builder.new
          position = close + 1
        else
          message.raise "unsupported % sequence '%#{following}' in the rejection message for '#{@field}'; write %% for a percent sign"
        end
      end
      part << text.byte_slice(position)
      list_of_parts << part.to_s
    end

    private def scalar(node : ASTNode, scope : Type) : Scalar
      if node.is_a?(StringLiteral) && @value_type == @value_type.program.string
        node.value
      elsif node.is_a?(BoolLiteral) && @value_type.bool_type?
        node.value
      elsif integer? || @value_type.is_a?(FloatType)
        endpoint(node, scope)
      else
        node.raise "expected a #{@value_type} literal for '#{@field}'"
      end
    end
  end
end
