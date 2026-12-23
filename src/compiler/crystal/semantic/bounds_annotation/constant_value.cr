module Crystal
  struct BoundsAnnotation
    # Computes the number a constant named in `@[Bounds]` holds, the way the
    # program computes it.
    #
    # A constant's value is read from the constant's own namespace, so
    # `Sizes::LARGE` with `LARGE = BASE * 2` finds `Sizes::BASE`. The
    # arithmetic runs on the same primitive numbers the program uses, so it
    # keeps Crystal's typing and checks: `Int32::MAX + 1` overflows and
    # `UInt16::MAX.to_i32 + 1` is 65536. A value that is not built from
    # number literals, other constants, parentheses, the operators below and
    # checked conversions is refused, as is a constant that depends on itself.
    struct ConstantValue
      # The reason a constant has no compile-time number.
      class Refusal < Exception
      end

      # A float literal inside a constant that overflows or underflows the
      # width the program stores it at: the program would hold infinity or
      # zero, not the number written. The caller names the limit and the
      # field.
      class LiteralRefusal < Exception
        # The literal as written (`1.0e100_f32`).
        getter literal : String
        # The float rule's reading of it at that width.
        getter limit : FloatLimit
        # The constant whose value writes the literal.
        getter written_in : Const
        # The constant the limit names, which is computed from *written_in*
        # when the two differ.
        getter limit_constant : Const

        # Takes the refused literal, its reading, and the two constants the
        # caller's message names.
        def initialize(@literal : String, @limit : FloatLimit, @written_in : Const, @limit_constant : Const)
          super("#{@literal} #{@limit.explanation}")
        end
      end

      # The checked conversions a constant's value may call, by the kind of
      # number they return.
      CONVERSIONS = {
        "to_i8" => NumberKind::I8, "to_i16" => NumberKind::I16, "to_i32" => NumberKind::I32,
        "to_i64" => NumberKind::I64, "to_i128" => NumberKind::I128,
        "to_u8" => NumberKind::U8, "to_u16" => NumberKind::U16, "to_u32" => NumberKind::U32,
        "to_u64" => NumberKind::U64, "to_u128" => NumberKind::U128,
        "to_f32" => NumberKind::F32, "to_f64" => NumberKind::F64,
        "to_i" => NumberKind::I32, "to_u" => NumberKind::U32, "to_f" => NumberKind::F64,
      }

      # Takes the parameter name the error messages report.
      def initialize(@field : String)
        @list_of_open_constants = [] of Const
        # Every constant's number, so one that many others use is computed
        # once.
        @value_by_constant = {} of Const => Number::Primitive
        @value_by_constant.compare_by_identity
      end

      # Returns the number *limit* names: a constant path, or one a minus
      # sign negates (`-LIMIT`), looked up from *scope* the way a constant in
      # the method body is. Raises `TypeException` at *limit* when the path
      # names no constant or the constant has no compile-time number, and
      # `LiteralRefusal` for a float literal its width cannot hold.
      def evaluate(limit : ASTNode, scope : Type) : Number::Primitive
        path = BoundsAnnotation.constant_path(limit) || limit.raise "expected a constant path for '#{@field}', got #{limit}"
        target = scope.lookup_path(path)
        case target
        when Const
          begin
            value = value_of(target)
            return value if limit.is_a?(Path)
            unary("-", value) || raise Refusal.new("#{path} is unsigned, and an unsigned number has no negative")
          rescue refusal : Refusal
            limit.raise "cannot evaluate constant #{limit} for '#{@field}': #{refusal.message}"
          rescue error : OverflowError
            limit.raise "cannot evaluate constant #{limit} for '#{@field}': #{error.message}"
          end
        when Type
          path.raise "expected a number or a constant for '#{@field}', got type #{target}"
        when Nil
          if private_constant = scope.lookup_path(path, include_private: true)
            path.raise "private constant #{private_constant} referenced for '#{@field}'"
          end
          path.raise "undefined constant #{path} for '#{@field}'"
        else
          path.raise "expected a number or a constant for '#{@field}', got #{target}"
        end
      end

      private def value_of(constant : Const) : Number::Primitive
        @value_by_constant[constant] ||= compute(constant)
      end

      private def compute(constant : Const) : Number::Primitive
        if @list_of_open_constants.includes?(constant)
          raise Refusal.new(constant == @list_of_open_constants.first ? "it depends on itself" : "#{constant} depends on itself")
        end
        if constant.namespace.is_a?(EnumType)
          raise Refusal.new("#{constant} is an enum member, not a number")
        end

        @list_of_open_constants.push(constant)
        begin
          declared = constant.declared_type
          literal = constant.value
          # A literal with a declared type is stored at the width the
          # declaration gives it, so it is read at that width from the
          # start: `HUGE : Float32 = 1.0e400` overflows Float32.
          if declared && literal.is_a?(NumberLiteral)
            return declared_literal_value(constant, declared, literal)
          end

          value = value_of(literal, constant.namespace)
          value = declared_value(constant, declared, value) if declared
          value
        ensure
          @list_of_open_constants.pop
        end
      end

      private def value_of(node : ASTNode, scope : Type) : Number::Primitive
        case node
        when NumberLiteral
          literal_value(node, node.kind)
        when Path
          target = scope.lookup_path(node)
          raise Refusal.new("undefined constant #{node}") unless target
          raise not_a_number unless target.is_a?(Const)
          value_of(target)
        when Expressions
          raise not_a_number unless node.expressions.size == 1
          value_of(node.expressions.first, scope)
        when Call
          call_value(node, scope)
        else
          raise not_a_number
        end
      end

      private def call_value(call : Call, scope : Type) : Number::Primitive
        receiver = call.obj
        unless receiver && !call.named_args && !call.block && !call.block_arg
          raise not_a_number
        end
        operand = value_of(receiver, scope)
        result = case call.args.size
                 when 0 then unary(call.name, operand)
                 when 1 then binary(call.name, operand, value_of(call.args.first, scope))
                 end
        result || raise not_a_number
      rescue error : OverflowError | DivisionByZeroError | ArgumentError
        raise Refusal.new(error.message)
      end

      # Reads *literal* as the program stores it at *kind*. A float literal
      # is read by the float rule: one that rounds is stored rounded, as the
      # program stores it, and one that overflows or underflows is refused.
      # *written* is the literal as the source has it, for the refusal.
      private def literal_value(literal : NumberLiteral, kind : NumberKind, written : NumberLiteral = literal) : Number::Primitive
        unless kind.f32? || kind.f64?
          return kind.cast(literal.value)
        end
        limit = FloatLimit.read(literal.value, kind.f32?)
        problem = limit.problem
        if problem && (problem.overflows? || problem.underflows?)
          written_in = @list_of_open_constants.last? || raise Refusal.new("#{written} #{limit.explanation}")
          raise LiteralRefusal.new(written.to_s, limit, written_in, @list_of_open_constants.first)
        end
        kind.f32? ? limit.value.to_f32 : limit.value
      rescue error : OverflowError | ArgumentError
        raise Refusal.new(error.message)
      end

      private def unary(name : String, operand : Number::Primitive) : Number::Primitive?
        if kind = CONVERSIONS[name]?
          return kind.cast(operand)
        end
        case name
        when "+" then operand
        when "-"
          # Unsigned integers have no unary minus.
          -operand if operand.is_a?(Int::Signed) || operand.is_a?(Float::Primitive)
        end
      end

      private def binary(name : String, left : Number::Primitive, right : Number::Primitive) : Number::Primitive?
        if left.is_a?(Int::Primitive) && right.is_a?(Int::Primitive)
          case name
          when "+"  then left + right
          when "-"  then left - right
          when "*"  then left * right
          when "/"  then left / right
          when "//" then left // right
          when "%"  then left % right
          when "**" then left ** right
          when "&+" then left &+ right
          when "&-" then left &- right
          when "&*" then left &* right
          when "&"  then left & right
          when "|"  then left | right
          when "^"  then left ^ right
          when "<<" then left << right
          when ">>" then left >> right
          end
        else
          case name
          when "+" then left + right
          when "-" then left - right
          when "*" then left * right
          when "/" then left / right
          end
        end
      end

      # Applies `NAME : T = value` to a computed value the way the program
      # does: a value that already has a type of T stays as it is.
      private def declared_value(constant : Const, declared : ASTNode, value : Number::Primitive) : Number::Primitive
        program = constant.program
        type = constant.namespace.lookup_type?(declared, allow_typeof: false).try(&.remove_alias)
        actual = program.type_from_literal_kind(NumberKind.from_number(value))
        return value if type && actual.implements?(type)

        raise Refusal.new("its value does not match its declared type #{written_type(declared)}")
      end

      # Reads the literal of `NAME : T = literal` the way the program stores
      # it: a literal whose own type is a type of T keeps it, and any other
      # is autocast to the member of T the program picks (`LIMIT : UInt8? =
      # 255` is the UInt8 255; `LIMIT : UInt8 | Int64 = 255` is the Int64
      # 255).
      private def declared_literal_value(constant : Const, declared : ASTNode, literal : NumberLiteral) : Number::Primitive
        program = constant.program
        type = constant.namespace.lookup_type?(declared, allow_typeof: false).try(&.remove_alias)
        own_type = program.type_from_literal_kind(literal.kind)
        return literal_value(literal, literal.kind) if type && own_type.implements?(type)

        if type
          probe = NumberLiteral.new(literal.value, literal.kind)
          probe.type = own_type
          # The program's own autocast picks the member (or refuses).
          cast = MainVisitor.check_automatic_cast(program, probe, type)
          if cast.is_a?(NumberLiteral) && (number = cast_literal(cast, literal))
            return number
          end
        end
        raise Refusal.new("its value does not match its declared type #{written_type(declared)}")
      end

      # Reads an autocast literal in its new kind, or nil when the kind
      # cannot hold it. A float kind reads it by the float rule, so a
      # literal that overflows or underflows the declared type is refused
      # as *written*.
      private def cast_literal(literal : NumberLiteral, written : NumberLiteral) : Number::Primitive?
        literal_value(literal, literal.kind, written)
      rescue Refusal
        nil
      end

      # Prints a declared type as written: `UInt8?` rather than the union
      # the parser makes of it.
      private def written_type(declared : ASTNode) : String
        if declared.is_a?(Union) && declared.types.size == 2
          nil_member = declared.types.find { |member| member.is_a?(Path) && member.names == ["Nil"] }
          if nil_member
            other = declared.types.find { |member| !member.same?(nil_member) }
            return "#{other}?"
          end
        end
        declared.to_s
      end

      private def not_a_number : Refusal
        Refusal.new("its value is not a constant number expression")
      end
    end
  end
end
