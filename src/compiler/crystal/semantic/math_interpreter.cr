require "./semantic_visitor"

# Interprets math expressions like 1 + 2 for enum values and
# constant values that are being used for the N of a StaticArray.
struct Crystal::MathInterpreter
  # A missing key is new, nil marks a constant being evaluated, and an
  # integer is its completed value. Literals alone need no table.
  @values_by_constant : Hash(Const, Int::Primitive?)?

  def initialize(@path_lookup : Type, @visitor : SemanticVisitor? = nil, @target_type : IntegerType? = nil)
  end

  def interpret(node : ASTNode) : Int::Primitive
    evaluate(node)
  ensure
    # A later expression may see different constant values, even after an error.
    @values_by_constant = nil
  end

  private def evaluate(node : NumberLiteral) : Int::Primitive
    case node.kind
    when .signed_int?, .unsigned_int?
      target_kind = @target_type.try(&.kind) || node.kind
      case target_kind
      when .i8?   then node.value.to_i8? || node.raise "invalid Int8: #{node.value}"
      when .u8?   then node.value.to_u8? || node.raise "invalid UInt8: #{node.value}"
      when .i16?  then node.value.to_i16? || node.raise "invalid Int16: #{node.value}"
      when .u16?  then node.value.to_u16? || node.raise "invalid UInt16: #{node.value}"
      when .i32?  then node.value.to_i32? || node.raise "invalid Int32: #{node.value}"
      when .u32?  then node.value.to_u32? || node.raise "invalid UInt32: #{node.value}"
      when .i64?  then node.value.to_i64? || node.raise "invalid Int64: #{node.value}"
      when .u64?  then node.value.to_u64? || node.raise "invalid UInt64: #{node.value}"
      when .i128? then node.value.to_i128? || node.raise "invalid Int128: #{node.value}"
      when .u128? then node.value.to_u128? || node.raise "invalid UInt128: #{node.value}"
      else
        node.raise "enum type must be an integer, not #{target_kind}"
      end
    else
      node.raise "constant value must be an integer, not #{node.kind}"
    end
  end

  private def evaluate(node : Call) : Int::Primitive
    obj = node.obj
    if obj
      if obj.is_a?(Path)
        value = interpret_call_macro?(node)
        return value if value
      end

      case node.args.size
      when 0
        left = evaluate(obj)

        case node.name
        when "+" then +left
        when "-"
          case left
          when Int8   then -left
          when Int16  then -left
          when Int32  then -left
          when Int64  then -left
          when Int128 then -left
          else
            interpret_call_macro(node)
          end
        when "~" then ~left
        else
          interpret_call_macro(node)
        end
      when 1
        left = evaluate(obj)
        right = evaluate(node.args.first)

        case node.name
        when "+"  then left + right
        when "-"  then left - right
        when "*"  then left * right
        when "&+" then left &+ right
        when "&-" then left &- right
        when "&*" then left &* right
          # MathInterpreter only works with Integer and left / right : Float
          # when "/"  then left / right
        when "//" then left // right
        when "&"  then left & right
        when "|"  then left | right
        when "^"  then left ^ right
        when "<<" then left << right
        when ">>" then left >> right
        when "%"  then left % right
        else
          interpret_call_macro(node)
        end
      else
        node.raise "invalid constant value"
      end
    else
      interpret_call_macro(node)
    end
  rescue ex : OverflowError | DivisionByZeroError
    node.raise ex.message
  end

  private def interpret_call_macro(node : Call) : Int::Primitive
    interpret_call_macro?(node) ||
      node.raise("invalid constant value")
  end

  private def interpret_call_macro?(node : Call) : Int::Primitive?
    visitor = @visitor
    return unless visitor

    if node.global?
      node.scope = visitor.program
    else
      node.scope = visitor.scope? || visitor.current_type.metaclass
    end

    if visitor.expand_macro(node, raise_on_missing_const: false, first_pass: true)
      return evaluate(node.expanded.not_nil!)
    end

    nil
  end

  private def evaluate(node : Path) : Int::Primitive
    type = @path_lookup.lookup_type_var(node)
    case type
    when Const
      # Resolve the path first. Different namespaces can use the same name,
      # and multiple paths can share one constant in a chain like S1 + S1.
      values = @values_by_constant ||= Hash(Const, Int::Primitive?).new.compare_by_identity
      values.fetch(type) do
        values[type] = nil
        values[type] = evaluate(type.value)
      end || node.raise "can't infer type of constant #{type} (maybe the constant refers to itself?)"
    else
      node.raise "invalid constant value"
    end
  end

  private def evaluate(node : Expressions) : Int::Primitive
    if node.expressions.size == 1
      evaluate(node.expressions.first)
    else
      node.raise "invalid constant value"
    end
  end

  private def evaluate(node : ASTNode) : NoReturn
    node.raise "invalid constant value"
  end
end
