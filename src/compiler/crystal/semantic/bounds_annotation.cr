require "./bounds_annotation/constant_value"
require "./bounds_annotation/float_limit"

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
    # The range or list as the declaration writes it.
    getter rule_text : String = ""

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
          parameter = key == "returns" ? nil : parameter(method, pair)
          restriction = parameter ? parameter.restriction : method.return_type
          pair.raise "@[Bounds] requires an explicit type for '#{key}'" unless restriction
          scope = method.owner.instance_type
          if waits_for_a_call?(restriction, method, scope)
            pair.raise "@[Bounds] needs a concrete type for '#{key}', not #{restriction}"
          end
          if free_variable = free_variable_in(pair.value, method)
            free_variable.raise "'#{free_variable}' is a free variable of '#{method.name}', not a constant, in the bound for '#{key}'"
          end
          type = scope.lookup_type(restriction, allow_typeof: false)
          by_field[key] = new(key, type.remove_alias, pair.value, scope)
        end
      end
      by_field
    end

    # The first path in *rule* whose name the method body would read as one
    # of the method's `forall` variables, not as a constant or a class.
    private def self.free_variable_in(rule : ASTNode, method : Def) : Path?
      list_of_names = method.free_vars || return
      finder = FreeVariableFinder.new(list_of_names)
      rule.accept(finder)
      finder.found
    end

    # Finds the first path that starts with one of the given names.
    private class FreeVariableFinder < Visitor
      getter found : Path?

      def initialize(@list_of_names : Array(String))
      end

      def visit(node : Path) : Bool
        @found ||= node if !node.global? && @list_of_names.includes?(node.names.first)
        false
      end

      def visit(node : ASTNode) : Bool
        @found.nil?
      end
    end

    # Returns the ordinary parameter *pair* names. Raises TypeException for a
    # splat, double splat or block parameter, an external name, or no
    # parameter at all.
    private def self.parameter(method : Def, pair : NamedArgument) : Arg
      key = pair.name
      method.args.each_with_index do |arg, index|
        next unless arg.name == key
        pair.raise "'#{key}' is a splat parameter; @[Bounds] keys name ordinary parameters" if index == method.splat_index
        return arg
      end
      if method.double_splat.try(&.name) == key
        pair.raise "'#{key}' is a double splat parameter; @[Bounds] keys name ordinary parameters"
      end
      if method.block_arg.try(&.name) == key
        pair.raise "'#{key}' is a block parameter; @[Bounds] keys name ordinary parameters"
      end
      if labeled = method.args.find { |arg| arg.external_name == key }
        pair.raise "use the internal name '#{labeled.name}', not '#{key}'"
      end
      pair.raise "unknown @[Bounds] parameter '#{key}' on '#{method.name}'"
    end

    # Whether *restriction* has no type of its own until a call gives it
    # one. No stage gives a method's `forall` variables or its owner's type
    # parameters a type before a call binds them, so this reads the
    # restriction as written, by the rules of the stages that bind them
    # later (see `TypeVariableReader`).
    def self.waits_for_a_call?(restriction : ASTNode, method : Def, scope : Type) : Bool
      list_of_names = method.free_vars.try(&.dup) || [] of String
      if scope.is_a?(GenericType)
        list_of_names.concat(scope.type_vars)
      end
      reader = TypeVariableReader.new(list_of_names, scope)
      restriction.accept(reader)
      reader.found?
    end

    # Reads a type restriction for what only a call can settle:
    #
    # - `typeof(...)`, which is typed where it is used;
    # - `_`, which takes the type of the argument;
    # - `self` in a generic type, which is the type before its parameters
    #   are known;
    # - a path that starts with a `forall` variable or a type parameter of
    #   the owner. The type lookup reads such a path through the variable
    #   (`T::Nested` under `forall T` is looked up inside whatever `T`
    #   becomes), so the first name decides, at any depth: in a union, a
    #   generic's type or named arguments, a proc type, a metaclass or a
    #   splat. `::T` names the top-level type;
    # - a path that starts with a type parameter of a generic parent or
    #   module, when the owner passes one of its own type parameters there.
    #   Under `class Pair < Crate(Int32)` that name means Int32.
    #
    # A generic's own name is a type, as the call matcher looks it up:
    # `T(Int32)` names a class `T` even under `forall T`.
    private class TypeVariableReader < Visitor
      getter? found : Bool = false

      @owner_is_generic : Bool

      def initialize(@list_of_variable_names : Array(String), @owner : Type)
        @owner_is_generic = @owner.is_a?(GenericType)
      end

      def visit(node : TypeOf) : Bool
        @found = true
        false
      end

      def visit(node : Underscore) : Bool
        @found = true
        false
      end

      def visit(node : Self) : Bool
        @found = true if @owner_is_generic
        false
      end

      def visit(node : Path) : Bool
        return false if node.global?
        first_name = node.names.first
        @found = true if @list_of_variable_names.includes?(first_name) || inherits_unbound?(first_name)
        false
      end

      # Whether *name* is a parent's type parameter that has no type until
      # the owner's own type parameters do.
      private def inherits_unbound?(name : String) : Bool
        return false unless @owner_is_generic
        found = @owner.lookup_path(Path.new(name))
        found.is_a?(Type) && waits_for_the_owner?(found)
      end

      # Whether *type*, passed on to a parent, holds one of the owner's type
      # parameters. `Type#unbound?` does not look inside a splat (`*U`) or a
      # metaclass (`U.class`), alone or as part of another type.
      private def waits_for_the_owner?(type : Type) : Bool
        case type
        when TypeSplat              then true
        when UnionType              then type.union_types.any? { |member| waits_for_the_owner?(member) }
        when TupleInstanceType      then type.tuple_types.any? { |member| waits_for_the_owner?(member) }
        when NamedTupleInstanceType then type.entries.any? { |entry| waits_for_the_owner?(entry.type) }
        when GenericInstanceType
          type.type_vars.each_value.any? { |type_var| type_var.is_a?(Var) && waits_for_the_owner?(type_var.type) }
        else
          instance_type = type.instance_type
          instance_type.same?(type) ? type.unbound? : waits_for_the_owner?(instance_type)
        end
      end

      def visit(node : Generic) : Bool
        node.type_vars.each &.accept(self)
        if list_of_named = node.named_args
          list_of_named.each &.value.accept(self)
        end
        false
      end

      def visit(node : ASTNode) : Bool
        !@found
      end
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
      @rule_text = rule.to_s

      case rule
      when RangeLiteral
        @minimum_name = name_of(rule.from)
        @maximum_name = name_of(rule.to)
        first = endpoint(rule.from, scope, "a range end")
        last = endpoint(rule.to, scope, "a range end")
        excluded = nil
        if rule.exclusive?
          excluded = last
          @excluded_maximum = last if @maximum_name
          if last.is_a?(IntegerEdge)
            rule.raise "empty range for '#{@field}'" if last <= first
            last = BoundsAnnotation.previous_integer(last)
          else
            last = previous_float(last)
          end
        end
        rule.raise "empty range for '#{@field}'" if first > last
        # An exclusive end is checked as its inclusive predecessor.
        check_integer_domain(rule.from, first)
        check_integer_domain(rule.to, last, excluded)
        @minimum = first
        @maximum = last
      when ArrayLiteral
        rule.raise "@[Bounds] expects a nonempty list of scalar literals for '#{@field}'" if rule.elements.empty?
        if rule.of || rule.name
          rule.raise "write the allowed values for '#{@field}' as a plain list, such as [1, 2], without a type or a percent literal"
        end
        unless @value_type == @value_type.program.string || @value_type.bool_type? || integer? || @value_type.is_a?(FloatType)
          rule.raise "allowed-value lists take String, Bool, integer or float values; '#{@field}' is #{@value_type}"
        end
        values = rule.elements.map { |element| scalar(element, scope) }
        rule.raise "duplicate allowed value for '#{@field}'" unless values.uniq.size == values.size
        @list_of_values = values
        @list_of_value_names = rule.elements.map { |element| name_of(element) }
      when SymbolLiteral
        expected = @nullable ? "nilable" : "non_nil"
        rule.raise "'#{@field}' is :#{expected} according to its type" unless rule.value == expected
      when Expressions
        rule.raise "remove the parentheses around the rule for '#{@field}'" if rule.keyword.paren?
        rule.raise "@[Bounds] expects a range, allowed values, :nilable or :non_nil for '#{@field}'"
      else
        rule.raise "@[Bounds] expects a range, allowed values, :nilable or :non_nil for '#{@field}'"
      end
    end

    # Whether the field has only a nilability marker: no range and no list.
    def marker? : Bool
      @minimum.nil? && @list_of_values.nil?
    end

    # Whether a range measures characters, array items or bytes.
    def length? : Bool
      @value_type == @value_type.program.string || !@element_type.nil? || bytes?
    end

    # Whether the field is `Bytes` (`Slice(UInt8)`), whose range counts
    # bytes.
    def bytes? : Bool
      program = @value_type.program
      slice = @value_type.as?(GenericClassInstanceType)
      !slice.nil? && slice.generic_type == program.slice && slice.type_vars.values.first.type == program.uint8
    end

    # What a length range counts, for messages and docs.
    def length_unit : String
      if bytes?
        "bytes"
      elsif @element_type
        "items"
      else
        "characters"
      end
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

    # Reads one range end or listed number in the field's terms. Integer
    # domains are checked by the caller, after an exclusive end is
    # normalized; float limits are converted and checked here. *role* names
    # the place in refusals ("a range end", "a listed value").
    private def endpoint(node : ASTNode, scope : Type, role : String) : Edge
      node.raise "'#{@field}' needs both range ends" if node.is_a?(Nop)
      return named_endpoint(node, scope) if BoundsAnnotation.constant_path(node)
      unless node.is_a?(NumberLiteral) || node.is_a?(StringLiteral) || node.is_a?(BoolLiteral) ||
             node.is_a?(CharLiteral) || node.is_a?(SymbolLiteral) || node.is_a?(NilLiteral)
        requirement = role == "a range end" ? "a number literal" : "a literal"
        node.raise "#{role} for '#{@field}' must be #{requirement}, a constant path or a negated constant path, not #{node}; put the expression in its own constant"
      end
      if length? || integer?
        unless node.is_a?(NumberLiteral) && (node.kind.signed_int? || node.kind.unsigned_int?)
          node.raise "expected an integer for '#{@field}'"
        end
        number = node.value.to_i128? || node.value.to_u128?
        unless number
          low, high = integer_limits
          node.raise "limit for '#{@field}' is outside #{low}..#{high}"
        end
        number
      elsif @value_type.is_a?(FloatType)
        node.raise "expected a number for '#{@field}'" unless node.is_a?(NumberLiteral)
        float_literal(node)
      else
        unsupported_range(node)
      end
    end

    # Converts the number a constant holds to the field's terms. Integer
    # domains are checked by the caller, like a literal's; a float field
    # takes the value only under the float rule (`FloatLimit`).
    private def named_endpoint(path : ASTNode, scope : Type) : Edge
      if length? || integer?
        value = constant_number(path, scope)
        unless value.is_a?(Int::Primitive)
          path.raise "constant #{path} is a #{value.class}; expected an integer for '#{@field}'"
        end
        # Only UInt128 holds values above Int128::MAX.
        value.is_a?(UInt128) && value > Int128::MAX ? value : value.to_i128
      elsif @value_type.is_a?(FloatType)
        value = constant_number(path, scope)
        limit = FloatLimit.of(value, float32?)
        return limit.value if limit.accepted?
        path.raise "limit #{path} = #{value} for '#{@field} : #{@value_type}' #{limit.explanation}"
      else
        unsupported_range(path)
      end
    end

    # Evaluates the constant *path* names. A float literal inside it that
    # its own width cannot hold is refused here, where the field is known.
    private def constant_number(path : ASTNode, scope : Type) : Number::Primitive
      ConstantValue.new(@field).evaluate(path, scope)
    rescue refusal : ConstantValue::LiteralRefusal
      # The literal sits in the limit's own value, or in a constant the
      # limit is computed from: name the one to change.
      holder = refusal.written_in.same?(refusal.limit_constant) ? "holds" : "is #{refusal.limit_constant.value}, and #{refusal.written_in} holds"
      path.raise "limit #{path} for '#{@field} : #{@value_type}' #{holder} #{refusal.literal}, which #{refusal.limit.explanation}"
    end

    # Refuses an integer edge outside the field's domain. *excluded* is the
    # end as written when *value* is the last value before it.
    private def check_integer_domain(node : ASTNode, value : Edge, excluded : Edge? = nil) : Nil
      return unless value.is_a?(IntegerEdge) && (length? || integer?)
      low, high = integer_limits
      return if low <= value <= high
      if excluded
        label = if BoundsAnnotation.constant_path(node)
                  "#{node} = #{excluded}"
                elsif node.is_a?(NumberLiteral)
                  node.value
                else
                  node.to_s
                end
        node.raise "the last value before #{label} for '#{@field}' is #{value}, outside #{low}..#{high}"
      elsif BoundsAnnotation.constant_path(node)
        node.raise "limit #{node} = #{value} for '#{@field}' is outside #{low}..#{high}"
      else
        node.raise "limit for '#{@field}' is outside #{low}..#{high}"
      end
    end

    # Reads a number literal on a float field under the float rule
    # (`FloatLimit`): the number its text writes must be a value of the
    # field's width.
    private def float_literal(node : NumberLiteral) : Float64
      limit = FloatLimit.read(node.value, float32?)
      return limit.value if limit.accepted?
      node.raise "limit #{node} for '#{@field} : #{@value_type}' #{limit.explanation}"
    end

    private def float32? : Bool
      @value_type == @value_type.program.float32
    end

    # Refuses a range or a listed number on a field that has no numeric
    # value, length or single float precision.
    private def unsupported_range(node : ASTNode) : NoReturn
      if @value_type == @value_type.program.float
        node.raise "@[Bounds] needs Float32 or Float64 for '#{@field}', not the abstract Float"
      end
      if @value_type == @value_type.program.number
        node.raise "@[Bounds] needs one number type for '#{@field}', not the abstract Number"
      end
      if @value_type.is_a?(GenericType)
        node.raise "@[Bounds] needs the arguments of the generic type for '#{@field}', not #{@value_type} alone"
      end
      node.raise "a range applies to numbers, String characters, Array items or Bytes; '#{@field}' is #{@value_type}"
    end

    # A limit that names a constant is printed as written: `LIMIT`,
    # `-LIMIT`.
    private def name_of(node : ASTNode) : String?
      node.to_s if BoundsAnnotation.constant_path(node)
    end

    # The constant path a limit names: the path itself, or the path a
    # single minus sign negates (`-LIMIT`). Nil for anything else.
    def self.constant_path(node : ASTNode) : Path?
      return node if node.is_a?(Path)
      return nil unless node.is_a?(Call) && node.name == "-" && node.args.empty?
      return nil if node.named_args || node.block || node.block_arg
      node.obj.as?(Path)
    end

    # Reads `{limit, "message"}`, `{limit, ExceptionClass}` or
    # `{limit, ExceptionClass, "message"}` and returns the limit.
    private def read_rejection(contract : TupleLiteral, scope : Type) : ASTNode
      parts = contract.elements
      limit = parts.first
      second = parts[1]?
      class_name = second if parts.size == 3 || second.is_a?(Path)
      message = parts.size == 3 ? parts[2] : (second unless class_name)
      if message.is_a?(StringInterpolation)
        message.raise "the rejection message for '#{@field}' must be one string in quotes, written without a heredoc or an interpolation"
      end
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
        value = endpoint(node, scope, "a listed value")
        check_integer_domain(node, value)
        value
      else
        node.raise "expected a #{@value_type} literal for '#{@field}'"
      end
    end
  end
end
