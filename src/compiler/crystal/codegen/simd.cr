require "./codegen"

# Code generation for the `:simd` primitive: the operations of the SIMD vector
# types (`Float32x4`, `Int32x4`), each lowered to one LLVM vector instruction or
# vector intrinsic. The method name selects the operation, as it does for
# `:binary`. On a target without vector registers LLVM's legalizer splits each
# instruction into scalar ones, so the result is the same everywhere, apart from
# the sign and payload of a NaN, which IEEE 754 leaves open.
class Crystal::CodeGenVisitor
  def codegen_primitive_simd(call, node, target_def, call_args)
    call_args = simd_arguments_in_declared_order(target_def, call_args)
    owner = target_def.owner
    if owner.is_a?(SimdVectorType)
      codegen_simd_instance_method(call, target_def, owner, call_args)
    elsif owner.is_a?(MetaclassType) && (vector_type = owner.instance_type).is_a?(SimdVectorType)
      codegen_simd_class_method(call, target_def, vector_type, call_args)
    else
      raise "BUG: the :simd primitive is only for SIMD vector types, not #{owner}"
    end
  end

  # A primitive called with named arguments out of order is reached through an
  # expansion whose parameters follow the call's order (see
  # `Def#expand_default_arguments`). The operations below read their arguments
  # by declared position, so they are put back in that order by name. Anything
  # before the arguments proper (the receiver, or a metaclass) stays in front.
  private def simd_arguments_in_declared_order(target_def, call_args)
    return call_args if target_def.name == target_def.original_name

    given_names = target_def.args.map(&.external_name)
    leading_count = call_args.size - given_names.size
    in_declared_order = target_def.simd_declared_parameter_names.map do |declared_name|
      call_args[leading_count + given_names.index!(declared_name)]
    end
    call_args[0, leading_count] + in_declared_order
  end

  # Class methods: *call_args* may start with the metaclass, so the arguments
  # proper are the last ones.
  private def codegen_simd_class_method(call, target_def, vector_type, call_args)
    llvm_vector_type = llvm_type(vector_type)
    arguments = call_args.last(target_def.args.size)

    case target_def.original_name
    when "new"
      vector = llvm_vector_type.undef
      vector_type.lane_count.times do |lane|
        vector = builder.insert_element(vector, arguments[lane], int32(lane))
      end
      vector
    when "splat"
      codegen_simd_splat(llvm_vector_type, vector_type, arguments[0])
    when "load"
      codegen_simd_load(llvm_vector_type, arguments[0], vector_type.element_type.bytes)
    when "load_aligned"
      codegen_simd_load(llvm_vector_type, arguments[0], vector_type.bytes)
    when "from_bits"
      builder.bit_cast arguments[0], llvm_vector_type
    else
      raise "BUG: unhandled SIMD class method #{vector_type}.#{target_def.original_name}"
    end
  end

  private def codegen_simd_instance_method(call, target_def, vector_type, call_args)
    float_lanes = vector_type.element_type.is_a?(FloatType)
    receiver = call_args[0]

    case target_def.original_name
    when "unsafe_fetch"
      builder.extract_element(receiver, call_args[1])
    when "store"
      codegen_simd_store(receiver, call_args[1], vector_type.element_type.bytes)
    when "store_aligned"
      codegen_simd_store(receiver, call_args[1], vector_type.bytes)
    when "shuffle_lanes"
      codegen_simd_shuffle(call, target_def, vector_type, receiver, call_args[1], call_args[2..])
    when "swizzle"
      codegen_simd_shuffle(call, target_def, vector_type, receiver, receiver, call_args[1..])
    when "to_bits"
      builder.bit_cast receiver, llvm_type(target_def.type)
    when "to_f32"
      builder.si2fp receiver, llvm_type(target_def.type)
    when "-"
      return builder.fneg(receiver) if call_args.size == 1
      codegen_simd_binary(target_def.original_name, float_lanes, receiver, call_args[1])
    when "~"
      builder.not receiver
    when "+", "*", "/", "&+", "&-", "&*", "&", "|", "^"
      codegen_simd_binary(target_def.original_name, float_lanes, receiver, call_args[1])
    when "lanes_equal", "lanes_not_equal", "lanes_less_than", "lanes_less_or_equal",
         "lanes_greater_than", "lanes_greater_or_equal"
      codegen_simd_compare(target_def.original_name, float_lanes, receiver, call_args[1], llvm_type(target_def.type))
    when "min", "max"
      if float_lanes
        codegen_simd_float_min_max(target_def.original_name, vector_type, receiver, call_args[1])
      else
        codegen_simd_intrinsic("llvm.s#{target_def.original_name}", vector_type, [receiver, call_args[1]])
      end
    when "abs"
      codegen_simd_intrinsic("llvm.fabs", vector_type, [receiver])
    when "sqrt"
      codegen_simd_intrinsic("llvm.sqrt", vector_type, [receiver])
    when "fma"
      codegen_simd_intrinsic("llvm.fma", vector_type, [receiver, call_args[1], call_args[2]])
    when "select_lanes"
      if_true = call_args[1]
      condition = builder.icmp LLVM::IntPredicate::NE, receiver, llvm_type(vector_type).null
      builder.select condition, if_true, call_args[2]
    else
      raise "BUG: unhandled SIMD method #{vector_type}##{target_def.original_name}"
    end
  end

  private def codegen_simd_splat(llvm_vector_type, vector_type, scalar)
    first_lane = builder.insert_element(llvm_vector_type.undef, scalar, int32(0))
    lane_zero_mask = LLVM::Type.const_vector(Array.new(vector_type.lane_count) { int32(0) })
    builder.shuffle_vector(first_lane, llvm_vector_type.undef, lane_zero_mask)
  end

  private def codegen_simd_load(llvm_vector_type, pointer, alignment)
    value = builder.load(llvm_vector_type, pointer)
    value.alignment = alignment
    value
  end

  private def codegen_simd_store(vector, pointer, alignment)
    builder.store(vector, pointer).alignment = alignment
    llvm_nil
  end

  # Lane *n* of the result is lane *n* of the receiver followed by *right*
  # (indices `0...lane_count` pick from the receiver, `lane_count...2 * lane_count`
  # from *right*). Every index must be an integer literal, so the mask is known
  # when the code is generated.
  private def codegen_simd_shuffle(call, target_def, vector_type, left, right, index_args)
    unless call
      target_def.raise "#{target_def.original_name} needs integer literal lane indices, so it can only be called directly"
    end

    # The semantic check (`Call#check_simd_lane_indices`) has already refused
    # every index that is not a literal in range; these are its backstop.
    index_limit = target_def.original_name == "swizzle" ? vector_type.lane_count : 2 * vector_type.lane_count
    mask = index_args.map do |index_arg|
      call.raise "lane index must be an integer literal" unless index_arg.constant?

      index = index_arg.const_int_get_sext_value
      unless 0 <= index < index_limit
        call.raise "lane index #{index} out of range (0...#{index_limit})"
      end
      int32(index)
    end
    builder.shuffle_vector(left, right, LLVM::Type.const_vector(mask))
  end

  private def codegen_simd_binary(op, float_lanes, left, right)
    if float_lanes
      case op
      when "+" then builder.fadd left, right
      when "-" then builder.fsub left, right
      when "*" then builder.fmul left, right
      when "/" then builder.fdiv left, right
      else          raise "BUG: unhandled float SIMD operator #{op}"
      end
    else
      case op
      when "&+" then builder.add left, right
      when "&-" then builder.sub left, right
      when "&*" then builder.mul left, right
      when "&"  then builder.and left, right
      when "|"  then builder.or left, right
      when "^"  then builder.xor left, right
      else           raise "BUG: unhandled integer SIMD operator #{op}"
      end
    end
  end

  # A lane-wise comparison, widened to a mask of the same lane width: every bit
  # set where the comparison holds, none where it does not.
  private def codegen_simd_compare(op, float_lanes, left, right, mask_type)
    lanes = if float_lanes
              predicate = case op
                          when "lanes_equal"         then LLVM::RealPredicate::OEQ
                          when "lanes_not_equal"     then LLVM::RealPredicate::UNE
                          when "lanes_less_than"     then LLVM::RealPredicate::OLT
                          when "lanes_less_or_equal" then LLVM::RealPredicate::OLE
                          when "lanes_greater_than"  then LLVM::RealPredicate::OGT
                          else                            LLVM::RealPredicate::OGE
                          end
              builder.fcmp predicate, left, right
            else
              predicate = case op
                          when "lanes_equal"         then LLVM::IntPredicate::EQ
                          when "lanes_not_equal"     then LLVM::IntPredicate::NE
                          when "lanes_less_than"     then LLVM::IntPredicate::SLT
                          when "lanes_less_or_equal" then LLVM::IntPredicate::SLE
                          when "lanes_greater_than"  then LLVM::IntPredicate::SGT
                          else                            LLVM::IntPredicate::SGE
                          end
              builder.icmp predicate, left, right
            end
    builder.sext lanes, mask_type
  end

  # IEEE 754-2019 `minimum` / `maximum` of each pair of lanes: a NaN in either
  # lane gives a NaN, and `-0.0` orders below `0.0`. LLVM 19 and later select
  # `llvm.minimum` / `llvm.maximum` on every target the compiler builds for
  # (`f32x4.min` on wasm32, `fmin` on aarch64); older x86 backends stop with
  # "Cannot select: fminimum", so with those this builds the same results from
  # compares and selects.
  private def codegen_simd_float_min_max(name, vector_type, left, right)
    {% if LibLLVM::IS_LT_190 %}
      codegen_simd_portable_min_max(name, vector_type, left, right)
    {% else %}
      codegen_simd_intrinsic("llvm.#{name}imum", vector_type, [left, right])
    {% end %}
  end

  # `minimum` / `maximum` without the intrinsic. Ordered lanes take the smaller
  # (larger) value; equal lanes take the bitwise OR (AND) of both, which is the
  # value itself, or `-0.0` (`0.0`) for a pair of opposite zeros; an unordered
  # pair takes `left + right`, a NaN.
  private def codegen_simd_portable_min_max(name, vector_type, left, right)
    bits_type = llvm_context.int32.vector(vector_type.lane_count)
    left_bits = builder.bit_cast left, bits_type
    right_bits = builder.bit_cast right, bits_type
    if name == "min"
      ordered_pick = builder.select builder.fcmp(LLVM::RealPredicate::OLT, left, right), left, right
      tie_bits = builder.or left_bits, right_bits
    else
      ordered_pick = builder.select builder.fcmp(LLVM::RealPredicate::OGT, left, right), left, right
      tie_bits = builder.and left_bits, right_bits
    end
    tie = builder.bit_cast tie_bits, llvm_type(vector_type)
    non_nan_pick = builder.select builder.fcmp(LLVM::RealPredicate::OEQ, left, right), tie, ordered_pick
    builder.select builder.fcmp(LLVM::RealPredicate::UNO, left, right), builder.fadd(left, right), non_nan_pick
  end

  private def codegen_simd_intrinsic(name, vector_type, args)
    llvm_vector_type = llvm_type(vector_type)
    element_suffix = vector_type.element_type.is_a?(FloatType) ? "f" : "i"
    full_name = "#{name}.v#{vector_type.lane_count}#{element_suffix}#{8 * vector_type.element_type.bytes}"
    intrinsic = fetch_typed_fun(@llvm_mod, full_name) do
      LLVM::Type.function(Array.new(args.size, llvm_vector_type), llvm_vector_type)
    end
    call intrinsic, args
  end
end
