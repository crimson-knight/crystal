require "./codegen"

# A class var whose initializer is a struct built only from literals, like
#
# ```
# struct Vec2
#   def initialize(@x : Float32, @y : Float32)
#   end
#
#   ZERO = Vec2.new(0.0_f32, 0.0_f32)
# end
#
# class Foo
#   @@origin = Vec2::ZERO
# end
# ```
#
# gets that struct as the static initializer of its global, the way a class
# var initialized with a primitive or enum constant does (see
# `create_initialize_class_var_function`). It then has no init function and no
# init flag, so reading it or taking a pointer to it is a plain global access.
#
# Only initializers that run no code with an observable effect qualify: a
# number, bool or char literal; a constant whose value qualifies and that
# nothing takes a pointer to; or `new` on a non-generic struct whose
# `initialize` only assigns its arguments to instance vars, and whose instance
# var initializers qualify too. Every value must have exactly the type of the
# slot it goes in, so no union or autocast is involved. Anything else returns
# nil, and the class var keeps its init function.
class Crystal::CodeGenVisitor
  # How deep a struct can nest inside another before giving up.
  STATIC_STRUCT_MAX_DEPTH = 16

  # The static value of every class var asked about so far, or nil, by the
  # class var's object id (see `#static_class_var_value`).
  @static_class_var_values = {} of UInt64 => LLVM::Value?

  # The static LLVM value of *class_var*'s initializer, or nil when it must
  # run as code. Decided once per class var from the program alone, whatever
  # order codegen visits functions in, so the IR-skip trace can record it
  # (see `#ir_class_var_state`). Generates into the main module.
  def static_class_var_value(class_var : MetaTypeVar) : LLVM::Value?
    key = class_var.object_id
    return @static_class_var_values[key] if @static_class_var_values.has_key?(key)

    initializer = class_var.initializer
    value = static_class_var_initializer(class_var, initializer.node) if initializer && !class_var.uninitialized?
    @static_class_var_values[key] = value
  end

  # The static LLVM value of *node*, the initializer of *class_var*, or nil
  # when the initializer must run as code.
  private def static_class_var_initializer(class_var : MetaTypeVar, node : ASTNode) : LLVM::Value?
    type = class_var.type
    return nil unless type.is_a?(NonGenericClassType) && type.struct?
    return nil unless node.type? == type

    in_main { static_value(node, 0) }
  end

  private def static_value(node : ASTNode, depth : Int32) : LLVM::Value?
    return nil if depth > STATIC_STRUCT_MAX_DEPTH

    case node
    when NumberLiteral, BoolLiteral, CharLiteral
      static_literal_value(node)
    when Path
      static_constant_value(node, depth)
    when Call
      static_struct_new_value(node, depth)
    end
  end

  private def static_literal_value(node : NumberLiteral | BoolLiteral | CharLiteral) : LLVM::Value?
    return nil unless node.type?.is_a?(PrimitiveType)

    # `visit` rather than `accept`: a literal makes no instruction, and
    # `accept` skips every node while the builder's block has ended.
    old_last = @last
    visit(node)
    value = @last
    @last = old_last
    value.constant? ? value : nil
  end

  private def static_constant_value(node : Path, depth : Int32) : LLVM::Value?
    const = node.target_const
    return nil unless const
    # A pointer to the constant can change its value at run time.
    return nil if const.pointer_read?

    value = const.value
    return nil unless value.type? == node.type?

    static_value(value, depth + 1)
  end

  # The static value of `Type.new(args)` when `new` is the one the compiler
  # generates from an `initialize` (see `Def#fill_body_from_initialize`), and
  # that `initialize` only assigns its arguments to instance vars.
  #
  # The `initialize` is read from the type's own defs, as written: the typed
  # defs of a function codegen has finished may have released their bodies
  # (see `ReleasedBody`). An `initialize` from any ancestor, an included
  # module among them, disqualifies the type: `new` could call it.
  private def static_struct_new_value(call : Call, depth : Int32) : LLVM::Value?
    return nil unless call.name == "new"
    return nil if call.named_args || call.block || call.block_arg

    type = call.type?
    return nil unless type.is_a?(NonGenericClassType) && type.struct?
    return nil if type.abstract? || type.extern_union? || type.has_def?("finalize")
    # A parent struct could bring an `initialize` or instance vars of its own.
    return nil unless type.superclass == @program.struct
    return nil if type.ancestors.any?(&.has_def_without_parents?("initialize"))

    list_of_target_defs = call.target_defs
    return nil unless list_of_target_defs && list_of_target_defs.size == 1

    new_def = list_of_target_defs.first
    return nil unless new_def.new?
    return nil unless new_def.args.size == call.args.size

    ivar_values = static_instance_var_initializers(type, depth)
    return nil unless ivar_values

    defs_by_name = type.defs
    list_of_initialize_defs = defs_by_name ? defs_by_name["initialize"]? : nil
    if list_of_initialize_defs.nil? || list_of_initialize_defs.empty?
      # The argless `new`: allocate and run the instance var initializers.
      return nil unless call.args.empty?
    else
      arity = call.args.size
      candidates = list_of_initialize_defs.select { |metadata| !metadata.yields && metadata.min_size <= arity <= metadata.max_size }
      return nil unless candidates.size == 1

      initialize_def = candidates.first.def
      return nil if initialize_def.splat_index || initialize_def.double_splat || initialize_def.block_arg
      return nil unless initialize_def.args.size == arity

      arg_values = {} of String => {LLVM::Value, Type}
      initialize_def.args.zip(call.args) do |def_arg, call_arg|
        arg_type = call_arg.type?
        return nil unless arg_type
        value = static_value(call_arg, depth + 1)
        return nil unless value
        arg_values[def_arg.name] = {value, arg_type}
      end

      assigns = initialize_def.argument_assigns
      return nil unless assigns
      return nil unless static_initialize_assigns(type, assigns, arg_values, ivar_values)
    end

    static_struct_constant(type, ivar_values)
  end

  # The values the instance var initializers of *type* give, by instance var
  # name, or nil when one of them must run as code.
  private def static_instance_var_initializers(type : NonGenericClassType, depth : Int32) : Hash(String, LLVM::Value)?
    values = {} of String => LLVM::Value
    type.instance_vars_initializers.try &.each do |initializer|
      return nil unless initializer.meta_vars.empty?

      ivar = type.lookup_instance_var(initializer.name)
      return nil unless initializer.value.type? == ivar.type

      value = static_value(initializer.value, depth + 1)
      return nil unless value
      values[initializer.name] = value
    end

    values
  end

  # Applies *assigns* ({instance var, argument} names, see
  # `Def#argument_assigns`) to *ivar_values*. Returns false when an argument
  # does not have exactly the type of its instance var.
  private def static_initialize_assigns(type : NonGenericClassType, assigns : Array({String, String}),
                                        arg_values : Hash(String, {LLVM::Value, Type}),
                                        ivar_values : Hash(String, LLVM::Value)) : Bool
    assigns.each do |(ivar_name, arg_name)|
      arg = arg_values[arg_name]?
      return false unless arg

      ivar = type.lookup_instance_var?(ivar_name)
      return false unless ivar && ivar.type == arg[1]

      ivar_values[ivar_name] = arg[0]
    end

    true
  end

  # The LLVM constant of a *type* struct with *ivar_values*; an instance var
  # nothing assigns is zero, as `allocate` leaves it.
  private def static_struct_constant(type : NonGenericClassType, ivar_values : Hash(String, LLVM::Value)) : LLVM::Value?
    struct_type = llvm_struct_type(type)
    element_types = struct_type.struct_element_types
    ivars = type.all_instance_vars
    return nil unless element_types.size == ivars.size

    elements = Array(LLVM::Value).new(ivars.size)
    ivars.each_with_index do |(name, ivar), index|
      element_type = element_types[index]
      value = ivar_values[name]? || element_type.null
      return nil unless value.type == element_type
      elements << value
    end

    struct_type.const_named_struct(elements)
  end
end
