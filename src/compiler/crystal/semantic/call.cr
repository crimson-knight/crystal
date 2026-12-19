require "../syntax/ast"
require "../types"
require "./type_lookup"

class Crystal::Call
  property! scope : Type
  rare_property with_scope : Type?
  property! parent_visitor : MainVisitor
  # The defs this call resolved to. Nearly every call resolves to a single
  # def, which is stored directly; only a dispatch over several defs (or an
  # empty match list) keeps an array.
  @target_defs : Def | Array(Def) | Nil

  def target_defs : Array(Def)?
    defs = @target_defs
    defs.is_a?(Def) ? [defs] of Def : defs
  end

  def target_defs=(defs : Array(Def)?)
    @target_defs = defs && defs.size == 1 ? defs.unsafe_fetch(0) : defs
  end

  # Drops what only type inference reads: the visitor that typed this call
  # and the variables in scope before its block (see
  # `InferenceEdgeReleaser`).
  def release_inference_state : Nil
    @parent_visitor = nil
    self.before_vars = nil
  end

  # Resolves this call to *new_def* where it resolved to *old_def*, a typed
  # def of the same type that a build server typed again (see
  # `InferReuse::Retyper`).
  def retarget(old_def : Def, new_def : Def) : Nil
    defs = @target_defs
    if defs.same?(old_def)
      @target_defs = new_def
    elsif defs.is_a?(Array)
      defs.map! { |a_def| a_def.same?(old_def) ? new_def : a_def }
    end
    # The call observes its target defs even where it no longer lists them
    # as dependencies (type inference released those edges), so the next
    # build server finds it as a caller of *new_def*.
    unless replace_dependency(old_def, new_def)
      old_def.remove_observer(self)
      new_def.add_observer(self)
    end
  end

  # Yields each def this call resolved to, without building an array.
  def each_target_def(& : Def ->) : Nil
    defs = @target_defs
    if defs.is_a?(Def)
      yield defs
    elsif defs
      defs.each { |a_def| yield a_def }
    end
  end

  rare_property expanded : ASTNode?
  rare_property expanded_macro : Macro?
  rare_property subclass_notifier : Type?

  class RareFields
    property? uses_with_scope = false
    property? block_instance_sharing_disabled = false
  end

  def uses_with_scope? : Bool
    rare_fields = @rare_fields
    rare_fields ? rare_fields.uses_with_scope? : false
  end

  def uses_with_scope=(value : Bool)
    if value || @rare_fields
      rare_fields.uses_with_scope = value
    end
    value
  end

  # Set once this call's block type stopped matching a shared typed def: the
  # call keeps a private clone from then on (see `BlockInstance`).
  def block_instance_sharing_disabled? : Bool
    rare_fields = @rare_fields
    rare_fields ? rare_fields.block_instance_sharing_disabled? : false
  end

  class RetryLookupWithLiterals < ::Exception
    def initialize
      self.callstack = Exception::CallStack.empty
    end
  end

  def program
    scope.program
  end

  def target_def
    defs = @target_defs
    return defs if defs.is_a?(Def)
    ::raise "#{defs.size} target defs for #{self}" if defs

    ::raise "Zero target defs for #{self}"
  end

  # The lane indices of a SIMD lane permutation (`shuffle_lanes`, `swizzle`)
  # become the instruction's constant mask, so each one must be an integer
  # literal inside the lanes the permutation picks from. Checked here, where the
  # call's own arguments are known, so a type-only build refuses them too. Each
  # matched primitive is checked on its own (a union receiver matches one per
  # vector type), and an index passed by name is found by its name, in any
  # order. The call's arguments stay as written.
  private def check_simd_lane_indices(matches : Array(Def)) : Nil
    matches.each do |match|
      body = match.body
      next unless body.is_a?(Primitive) && body.name == "simd"

      vector_type = match.owner
      next unless vector_type.is_a?(SimdVectorType)

      index_limit = case match.original_name
                    when "shuffle_lanes" then 2 * vector_type.lane_count
                    when "swizzle"       then vector_type.lane_count
                    else                      next
                    end

      if spread = args.find { |arg| arg.is_a?(Splat) || arg.is_a?(DoubleSplat) }
        spread.raise "lane index must be an integer literal, such as 0 or 3"
      end

      match.simd_declared_parameter_names.last(vector_type.lane_count).each do |index_name|
        index_arg = argument_for_parameter(match, index_name)
        unless index_arg.is_a?(NumberLiteral) && (index_arg.kind.signed_int? || index_arg.kind.unsigned_int?)
          index_arg.raise "lane index must be an integer literal, such as 0 or 3"
        end

        index = index_arg.integer_value
        unless 0 <= index < index_limit
          index_arg.raise "lane index #{index} out of range (0...#{index_limit})"
        end
      end
    end
  end

  # The argument this call passes for *match*'s parameter named
  # *external_name*: the positional argument at that parameter's position, or
  # the named argument with that name.
  private def argument_for_parameter(match : Def, external_name : String) : ASTNode
    position = match.args.index!(&.external_name.==(external_name))
    return args[position] if position < args.size

    named_args.not_nil!.find!(&.name.==(external_name)).value
  end

  def recalculate
    obj = @obj
    obj_type = obj.type? if obj

    case obj_type
    when NoReturnType
      # A call on NoReturn will be NoReturn, so there's nothing to do
      return
    when LibType
      # `LibFoo.call` has a separate logic
      return recalculate_lib_call obj_type
    end

    # Check if its call is inside LibFoo
    # (can happen when assigning the call to a constant)
    if !obj && (lib_type = scope()).is_a?(LibType)
      return recalculate_lib_call lib_type
    end

    check_not_lib_out_args

    # We can't type a call if any argument has a NoReturn type
    #
    # Note: we could make `NoReturn` match any type and instantiate methods,
    # but it's a bit pointless because the call will never be made if we got
    # there with something that's NoReturn.
    #
    # The only problem is that we might be missing out some errors, for example:
    #
    # ```
    # def foo(x, y : Int32)
    # end
    #
    # x = exit
    #
    # # Here the second argument should produce an error, but it doesn't
    # foo(x, "y")
    # ```
    #
    # So this is definitely a tradeoff.
    return if args.any? &.type?.try &.no_return?
    return if named_args.try &.any? &.value.type?.try &.no_return?

    return unless obj_and_args_types_set?

    block = @block

    detach_block_instance_watchers(block) if block && @target_defs

    # This is a recalculation fired by the lookup of an outer recalculation
    # of this call, which left the call bound (see below).
    unbind_kept_target_defs

    old_target_defs = @target_defs
    if old_target_defs && !block && !self.block_arg && bound_to_target_defs_only?(old_target_defs)
      # Most recalculations find the target defs the call already has (a new
      # generic instance makes every call on a virtual type above it look
      # again). Unbinding from each def now and binding to the same defs
      # afterwards walks all their observer lists twice, so the call stays
      # bound and deaf to its defs during the lookup, and is only unbound if
      # the lookup finds something else.
      self.keeps_target_defs_bound = true
    elsif old_target_defs
      unbind_from old_target_defs
    end
    unbind_from block.break if block

    @target_defs = nil

    if block_arg = self.block_arg
      replace_block_arg_with_block(block_arg)
    end

    begin
      matches = lookup_matches
    rescue ex
      unbind_kept_target_defs
      ::raise ex
    end

    # If @target_defs is set here it means there was a recalculation
    # fired as a result of a recalculation. We keep the last one.

    return if @target_defs

    self.target_defs = matches
    check_simd_lane_indices(matches) if matches

    if keeps_target_defs_bound?
      self.keeps_target_defs_bound = false
      if bound_to?(matches)
        # The same defs: take in what they have to say now, as binding to
        # them again would.
        bind { }
      else
        unbind_from_all_dependencies
        bind_to matches if matches
      end
    elsif matches
      bind_to matches
    end
    bind_to block.break if block

    if (parent_visitor = @parent_visitor) && matches
      matches.each do |match|
        match.special_vars.try &.each do |special_var_name|
          special_var = match.vars.not_nil![special_var_name]
          parent_visitor.define_special_var(special_var_name, special_var)
        end
      end
    end
  end

  # Set while `recalculate` looks matches up without having unbound this call
  # from its target defs first.
  flag_property? keeps_target_defs_bound, 1

  # Target defs tell a call their type through `update`. A call that kept
  # its defs bound during a lookup does not listen, as if it were unbound.
  def update(from = nil)
    return if keeps_target_defs_bound?
    super
  end

  private def unbind_kept_target_defs : Nil
    return unless keeps_target_defs_bound?
    self.keeps_target_defs_bound = false
    unbind_from_all_dependencies
  end

  private def unbind_from_all_dependencies : Nil
    @dependencies.each &.remove_observer(self)
    @dependencies = SmallNodeList.new
  end

  # Are *target_defs* everything this call depends on?
  private def bound_to_target_defs_only?(target_defs : Def | Array(Def)) : Bool
    @dependencies.size == (target_defs.is_a?(Def) ? 1 : target_defs.size)
  end

  # Is this call bound to exactly *defs*, in this order?
  private def bound_to?(defs : Array(Def)?) : Bool
    return false unless defs && defs.size == @dependencies.size
    index = 0
    @dependencies.each do |dependency|
      return false unless dependency.same?(defs.unsafe_fetch(index))
      index += 1
    end
    true
  end

  def lookup_matches
    lookup_matches(with_autocast: false)
  rescue ex : RetryLookupWithLiterals
    lookup_matches(with_autocast: true)
  end

  def lookup_matches(*, with_autocast = false)
    if args.any? { |arg| arg.is_a?(Splat) || arg.is_a?(DoubleSplat) }
      lookup_matches_with_splat(with_autocast)
    else
      arg_types = args.map(&.type(with_autocast: with_autocast))
      named_args_types = NamedArgumentType.from_args(named_args, with_autocast)
      matches = lookup_matches_without_splat arg_types, named_args_types, with_autocast

      # If we checked for automatic casts, see if an ambiguous call was produced
      if with_autocast
        arg_types.each &.check_restriction_exception
        named_args_types.try &.each &.type.check_restriction_exception
      end

      matches
    end
  end

  def lookup_matches_with_splat(with_autocast)
    # Check if all splat are of tuples
    arg_types = Array(Type).new(args.size * 2)
    named_args_types = nil
    args.each_with_index do |arg, i|
      case arg
      when Splat
        case arg_type = arg.type
        when TupleInstanceType
          arg_types.concat arg_type.tuple_types
        when UnionType
          arg.raise "splatting a union #{arg_type} is not yet supported"
        else
          arg.raise "argument to splat must be a tuple, not #{arg_type}"
        end
      when DoubleSplat
        case arg_type = arg.type
        when NamedTupleInstanceType
          arg_type.entries.each do |entry|
            name, type = entry.name, entry.type

            named_args_types ||= [] of NamedArgumentType
            raise "duplicate key: #{name}" if named_args_types.any? &.name.==(name)
            named_args_types << NamedArgumentType.new(name, type, entry.loc)
          end
        when UnionType
          arg.raise "double splatting a union #{arg_type} is not yet supported"
        else
          arg.raise "argument to double splat must be a named tuple, not #{arg_type}"
        end
      else
        arg_types << arg.type(with_autocast: with_autocast)
      end
    end

    # Leave named arguments at the end, so double splat args come before them
    # (they will be passed in this order)
    if named_args = self.named_args
      named_args_types ||= [] of NamedArgumentType
      named_args.each do |named_arg|
        raise "duplicate key: #{named_arg.name}" if named_args_types.any? &.name.==(named_arg.name)
        named_args_types << NamedArgumentType.new(
          named_arg.name,
          named_arg.value.type(with_autocast: with_autocast),
          named_arg.location,
        )
      end
    end

    lookup_matches_without_splat arg_types, named_args_types, with_autocast: with_autocast
  end

  def lookup_matches_without_splat(arg_types, named_args_types, with_autocast)
    if obj = @obj
      lookup_matches_in(obj.type, arg_types, named_args_types, with_autocast: with_autocast)
    elsif name == "super"
      lookup_super_matches(arg_types, named_args_types, with_autocast: with_autocast)
    elsif name == "previous_def"
      lookup_previous_def_matches(arg_types, named_args_types, with_autocast: with_autocast)
    elsif with_scope = self.with_scope
      lookup_matches_with_scope_in with_scope, arg_types, named_args_types, with_autocast: with_autocast
    else
      lookup_matches_in scope, arg_types, named_args_types, with_autocast: with_autocast
    end
  end

  def lookup_matches_in(owner : AliasType, arg_types, named_args_types, self_type = nil, def_name = self.name, search_in_parents = true, with_autocast = false)
    lookup_matches_in(owner.remove_alias, arg_types, named_args_types, search_in_parents: search_in_parents, with_autocast: with_autocast)
  end

  def lookup_matches_in(owner : UnionType, arg_types, named_args_types, self_type = nil, def_name = self.name, search_in_parents = true, with_autocast = false)
    owner.union_types.flat_map { |type| lookup_matches_in(type, arg_types, named_args_types, search_in_parents: search_in_parents, with_autocast: with_autocast) }
  end

  def lookup_matches_in(owner : Program, arg_types, named_args_types, self_type = nil, def_name = self.name, search_in_parents = true, with_autocast = false)
    lookup_matches_in_type(owner, arg_types, named_args_types, self_type, def_name, search_in_parents: search_in_parents, with_autocast: with_autocast)
  end

  def lookup_matches_in(owner : FileModule, arg_types, named_args_types, self_type = nil, def_name = self.name, search_in_parents = true, with_autocast = false)
    lookup_matches_in program, arg_types, named_args_types, search_in_parents: search_in_parents, with_autocast: with_autocast
  end

  def lookup_matches_in(owner : NonGenericModuleType | GenericModuleInstanceType | GenericType, arg_types, named_args_types, self_type = nil, def_name = self.name, search_in_parents = true, with_autocast = false)
    attach_subclass_observer owner

    including_types = owner.including_types
    if including_types
      lookup_matches_in(including_types, arg_types, named_args_types, search_in_parents: search_in_parents, with_autocast: with_autocast)
    else
      [] of Def
    end
  end

  def lookup_matches_in(owner : LibType, arg_types, named_args_types, self_type = nil, def_name = self.name, search_in_parents = true, with_autocast = false)
    raise "lib fun call is not supported in dispatch"
  end

  def lookup_matches_in(owner : Type, arg_types, named_args_types, self_type = nil, def_name = self.name, search_in_parents = true, with_autocast = false)
    lookup_matches_in_type(owner, arg_types, named_args_types, self_type, def_name, search_in_parents: search_in_parents, with_autocast: with_autocast)
  end

  def lookup_matches_with_scope_in(owner, arg_types, named_args_types, with_autocast = false)
    signature = CallSignature.new(name, arg_types, block, named_args_types)

    matches = lookup_matches_checking_expansion(owner, signature, with_autocast: with_autocast)

    if matches.empty? && owner.class? && owner.abstract?
      matches = owner.virtual_type.lookup_matches(signature, analyze_all: with_autocast)
    end

    if matches.empty?
      self.uses_with_scope = false
      return lookup_matches_in scope, arg_types, named_args_types, with_autocast: with_autocast
    end

    self.uses_with_scope = true
    instantiate signature, matches, owner, self_type: nil, with_autocast: with_autocast
  end

  def lookup_matches_in_type(owner, arg_types, named_args_types, self_type, def_name, search_in_parents, search_in_toplevel = true, with_autocast = false)
    signature = CallSignature.new(def_name, arg_types, block, named_args_types)

    matches = check_tuple_indexer(owner, def_name, args, arg_types)
    matches ||= lookup_matches_checking_expansion(owner, signature, search_in_parents, with_autocast: with_autocast)

    # If we didn't find a match and this call doesn't have a receiver,
    # and we are not at the top level, let's try searching the top-level
    if matches.empty? && !obj && owner != program && search_in_toplevel
      program_matches = lookup_matches_with_signature(program, signature, search_in_parents, with_autocast)
      matches = program_matches unless program_matches.empty?
    end

    if matches.empty? && owner.class? && owner.abstract? && !super?
      matches = owner.virtual_type.lookup_matches(signature, analyze_all: with_autocast)
    end

    if matches.empty?
      defined_method_missing = owner.check_method_missing(signature, self)
      if defined_method_missing
        matches = owner.lookup_matches(signature, analyze_all: with_autocast)
      elsif with_scope = self.with_scope
        defined_method_missing = with_scope.check_method_missing(signature, self)
        if defined_method_missing
          matches = with_scope.lookup_matches(signature, analyze_all: with_autocast)
          self.uses_with_scope = true
        end
      end
    end

    # Reject partial matches. Lookup in this method is intentionally
    # restricted to a single owner, so it requires full type coverage.
    partial_match = !matches.cover_all? && !owner.abstract_leaf?

    # If the owner is abstract type without subclasses,
    # or if the owner is an abstract generic instance type,
    # don't give error on empty matches. This is to allow small code comments
    # without giving compile errors, which will anyway appear once you add
    # concrete subclasses and instances.
    empty_match = matches.empty? &&
                  (def_name == "new" || owner.metaclass? || !owner.abstract_leaf?)

    if partial_match || empty_match
      raise_matches_not_found(matches.owner || owner, def_name, arg_types, named_args_types, matches, with_autocast: with_autocast, number_autocast: !program.has_flag?("no_number_autocast"))
    end

    # If this call is an implicit call to self
    if !obj && !program_matches && !owner.is_a?(Program)
      parent_visitor.check_self_closured
    end

    instance_type = owner.instance_type
    if instance_type.is_a?(VirtualType)
      attach_subclass_observer instance_type.base_type
    end

    instantiate signature, matches, owner, self_type, with_autocast
  end

  def lookup_matches_checking_expansion(owner, signature, search_in_parents = true, with_autocast = false)
    # If this call is an expansion (because of default or named args) we must
    # resolve the call in the type that defined the original method, without
    # triggering a virtual lookup. But the context of lookup must be preserved.
    if expansion?
      matches = bubbling_exception do
        target = parent_visitor.typed_def.original_owner
        if search_in_parents
          target.lookup_matches(signature, analyze_all: with_autocast)
        else
          target.lookup_matches_without_parents(signature, analyze_all: with_autocast)
        end
      end
      matches.each do |match|
        match.context.instantiated_type = owner
        match.context.defining_type = parent_visitor.path_lookup.not_nil!
      end
      matches
    else
      bubbling_exception { lookup_matches_with_signature(owner, signature, search_in_parents, with_autocast) }
    end
  end

  def lookup_matches_with_signature(owner : Program, signature, search_in_parents, with_autocast)
    location = self.location
    if location && (filename = location.original_filename)
      matches = owner.lookup_private_matches(filename, signature, analyze_all: with_autocast)
    end

    if matches
      if matches.empty?
        matches = owner.lookup_matches(signature, analyze_all: with_autocast)
      end
    else
      matches = owner.lookup_matches(signature, analyze_all: with_autocast)
    end

    matches
  end

  def lookup_matches_with_signature(owner, signature, search_in_parents, with_autocast)
    if search_in_parents
      owner.lookup_matches(signature, analyze_all: with_autocast)
    else
      owner.lookup_matches_without_parents(signature, analyze_all: with_autocast)
    end
  end

  def instantiate(signature, matches, owner, self_type, with_autocast)
    matches.each &.remove_literals if with_autocast

    block = @block

    typed_defs = Array(Def).new(matches.size)

    single_match = matches.size == 1
    note_type_once_union_forward(matches) unless single_match

    matches.each do |match|
      check_visibility match
      check_type_bound_instance(match)

      # A `@[TypeOnce]` def is typed for the types it declares.
      called_match = match
      match = type_once_match(match, self_type, single_match)
      typed_once = !match.same?(called_match)

      yield_vars, block_arg_type = match_block_arg(match)
      use_cache = !block || match.def.block_arg

      if block && match.def.block_arg
        if block_arg_type.is_a?(ProcInstanceType)
          block_type = block_arg_type.return_type
        end
        use_cache = false unless block_type
      end

      lookup_self_type = self_type || match.context.instantiated_type
      if self_type
        lookup_arg_types = Array(Type).new(match.arg_types.size + 1)
        lookup_arg_types.push self_type
        lookup_arg_types.concat match.arg_types
      else
        lookup_arg_types = match.arg_types
      end
      match_owner = match.context.instantiated_type
      def_instance_owner = (self_type || match_owner).as(DefInstanceContainer)
      named_args_types = match.named_arg_types

      def_instance_key = DefInstanceKey.new(match.def.object_id, lookup_arg_types, block_type, named_args_types)
      typed_def = def_instance_owner.lookup_def_instance def_instance_key if use_cache

      # A def that yields to this call's block is shared with the other calls
      # that have the same def, argument types and block type.
      shares_block_instance = block && !use_cache && shares_block_instance?(match.def, block)
      if block && shares_block_instance
        typed_def = lookup_shared_block_instance(def_instance_owner, def_instance_key, block, yield_vars)
      end

      # Record file-level dependency for incremental compilation.
      # If a call in file A resolves to a def in file B, then A depends on B.
      if program.compiler.try(&.incremental?) &&
         (call_loc = self.location) && (def_loc = match.def.location)
        call_file = call_loc.original_filename
        def_file = def_loc.original_filename
        if call_file && def_file && call_file != def_file
          program.file_dependencies[call_file].add(def_file)
        end
      end

      newly_typed_def = nil
      unless typed_def
        typed_def, typed_def_args = prepare_typed_def_with_args(match.def, match_owner, lookup_self_type, match.arg_types, block_arg_type, named_args_types)
        newly_typed_def = typed_def
        program.infer_reuse_new_typed_defs.try &.<< typed_def
        program.infer_reuse_record.try &.add_uncached_call(match.def.name) unless use_cache
        def_instance_owner.add_def_instance(def_instance_key, typed_def) if use_cache
        # Later calls can reach this copy with narrower types than it declares.
        typed_def.type_once = match.def.type_once?
        program.type_once_typed += 1 if typed_once
        if recorder = program.strict_tool_recorder
          recorder.record_instance(match.def, self_type || match_owner, match.arg_types, named_args_types, block_arg_type, typed_def)
        end
        if records = program.instantiation_records
          records[typed_def.object_id] = InstantiationRecord.new(match.def, self_type || match_owner, match.arg_types, named_args_types, block_type, !use_cache)
        end
        if block && shares_block_instance
          restriction = match.def.block_arg.try(&.restriction)
          block_return_type_declared = restriction.is_a?(ProcNotation) ? !restriction.output.nil? : !restriction.nil?
          block_instance = BlockInstance.new(self, block, block_return_type_declared)
          typed_def.block_instance = block_instance
          def_instance_owner.add_block_def_instance(def_instance_key, typed_def)
          program.block_instance_stats.typed += 1
        end

        if typed_def_return_type = typed_def.return_type
          check_return_type(typed_def, typed_def_return_type, match, match_owner)
        end

        bubbling_exception do
          check_recursive_splat_call match.def, typed_def_args do
            visitor = MainVisitor.new(program, typed_def_args, typed_def)
            visitor.yield_vars = yield_vars
            visitor.match_context = match.context
            visitor.untyped_def = match.def
            visitor.call = self
            visitor.scope = lookup_self_type
            visitor.path_lookup = match.context.defining_type

            yields_to_block = block && !match.def.uses_block_arg?

            if yields_to_block
              raise_if_block_too_nested(match.def.block_nest)
              match.def.block_nest += 1
            end

            if typed_once
              begin
                typed_def.body.accept visitor
              rescue ex : CodeError
                raise_type_once_failure(typed_def, match, called_match, ex)
              end
            else
              typed_def.body.accept visitor
            end

            if yields_to_block
              match.def.block_nest -= 1
            end

            if visitor.is_initialize
              if match.def.macro_def?
                visitor.check_initialize_instance_vars_types(owner)
              end
              visitor.bind_initialize_instance_vars(owner)
            end

            visitor.release_inference_state if program.release_inference_state?
          end
        end

        # The typed copy is made: a macro-written body goes out of memory
        # again until another instantiation needs it.
        program.lazy_def_bodies_dropped_again += 1 if match.def.drop_body_again

        block_instance.ready = true if block_instance
      end

      program.type_once_reused += 1 if typed_once && !typed_def.same?(newly_typed_def)
      GenericTypeOnce::Probe.note(program, match, newly_typed_def) if newly_typed_def && GenericTypeOnce::Probe.enabled?
      check_type_once_callee_macro(typed_def, match)
      typed_defs << typed_def
    end

    typed_defs
  end

  private def shares_block_instance?(untyped_def : Def, block : Block) : Bool
    program.share_block_instances? && !untyped_def.uses_block_arg? && !block.fun_literal
  end

  # Returns a typed def that another call typed for the same def and argument
  # types and that this call's block can share, or `nil`.
  private def lookup_shared_block_instance(owner : DefInstanceContainer, key : DefInstanceKey, block : Block, yield_vars : Array(Var)?) : Def?
    candidates = owner.lookup_block_def_instances(key) || return nil
    stats = program.block_instance_stats

    # The call that typed a clone gets it back when it is typed again with
    # the same arguments: the clone is already bound to this block.
    candidates.each do |candidate|
      block_instance = candidate.block_instance || next
      if block_instance.first_block.same?(block) && block_instance.ready? && block_instance.shareable?
        stats.reused_by_first_call += 1
        # Matching the def's block parameter may have typed the block's
        # parameters from this match alone; merge the `yield`s back in.
        bind_block_to_yields(block, candidate, yield_vars)
        return candidate
      end
    end

    if block_instance_sharing_disabled?
      stats.note_unshared(candidates.first.name, "call went private earlier")
      return nil
    end

    compares_types = false
    typed_def = candidates.find { |candidate| candidate.block_instance.try(&.ignores_block?) }
    unless typed_def
      compares_types = true
      typed_def = if block.type?
                    find_block_instance_for_typed_block(candidates, block, yield_vars)
                  else
                    find_block_instance_for_untyped_block(candidates, block, yield_vars)
                  end
    end
    return nil unless typed_def

    block_instance = typed_def.block_instance.not_nil!
    watcher = BlockInstanceWatcher.new(typed_def, block_instance.first_block, block, self, compares_types)
    watcher.attach
    block_instance.add_watcher(watcher)
    stats.shared += 1
    typed_def
  end

  # The block has a type already (it was typed when the def's block
  # parameter was matched). A clone typed against a block of that same type
  # is the clone this call would type for itself.
  private def find_block_instance_for_typed_block(candidates : Array(Def), block : Block, yield_vars : Array(Var)?) : Def?
    block_type = block.type
    candidates.each do |candidate|
      block_instance = candidate.block_instance || next
      next unless block_instance.ready? && block_instance.accepts_sharing?(candidate)
      next unless block_instance.first_block.type?.same?(block_type)

      # Binding the block's parameters to the clone's `yield` expressions
      # can change the block's type, as it would with a private clone.
      bind_block_to_yields(block, candidate, yield_vars)
      return candidate if block.type?.same?(block_instance.first_block.type?)

      unbind_block_from_yields(block, candidate)
      program.block_instance_stats.note_unshared(candidate.name, "typed block changed type when bound")
      program.block_instance_stats.block_type_differs += 1
      return nil
    end
    program.block_instance_stats.note_unshared(candidates.first.name, "typed block, no clone with that block type")
    program.block_instance_stats.block_type_differs += 1
    nil
  end

  # The block has no type yet: it is typed at the def's first `yield`, or it
  # waits for its parameter types. Only clones whose `yield` expressions
  # cannot depend on the block are tried, because those expressions have the
  # same types in every clone, so any of them stands in for a private one.
  private def find_block_instance_for_untyped_block(candidates : Array(Def), block : Block, yield_vars : Array(Var)?) : Def?
    stats = program.block_instance_stats
    sharable = candidates.select do |candidate|
      block_instance = candidate.block_instance
      next false unless block_instance && block_instance.ready? && block_instance.accepts_sharing?(candidate)
      independent = block_instance.yields_independent_of_block?(candidate)
      stats.yields_depend_on_block += 1 unless independent
      independent
    end
    first = sharable.first?
    unless first
      reason = candidates.first.block_instance.try(&.dependence_reason) || "clone not ready"
      stats.note_unshared(candidates.first.name, "untyped block, no block-independent clone (#{reason})")
      return nil
    end

    unless block.visited?
      # A special var (`$~`) the def assigns is visible inside the block.
      if special_vars = first.special_vars
        special_vars.each do |name|
          parent_visitor.define_special_var(name, first.vars.not_nil![name])
        end
      end
    end
    bind_block_to_yields(block, first, yield_vars)
    unless block.visited?
      bubbling_exception { block.accept parent_visitor }
    end

    block_type = block.type?
    unless block_type
      stats.note_unshared(first.name, "untyped block stayed untyped")
      return nil
    end
    typed_def = sharable.find do |candidate|
      candidate.block_instance.not_nil!.first_block.type?.same?(block_type)
    end
    unless typed_def
      stats.note_unshared(first.name, "untyped block, no clone with its block type")
      stats.block_type_differs += 1
      return nil
    end

    bind_block_to_yields(block, typed_def, yield_vars)
    unless block.type?.same?(typed_def.block_instance.not_nil!.first_block.type?)
      stats.note_unshared(first.name, "untyped block changed type when bound")
      stats.block_type_differs += 1
      return nil
    end
    typed_def
  end

  # Stops *block*'s parameters from following the `yield`s of *typed_def*.
  def unbind_block_from_yields(block : Block, typed_def : Def) : Nil
    block_instance = typed_def.block_instance || return
    block.binder.try &.remove_yields(block_instance.yields)
  end

  private def bind_block_to_yields(block : Block, typed_def : Def, yield_vars : Array(Var)?) : Nil
    block_instance = typed_def.block_instance || return
    binder = block.binder ||= YieldBlockBinder.new(program, block)
    block_instance.yields.each { |node| binder.add_yield_once(node, yield_vars) }
    binder.update
  end

  private def detach_block_instance_watchers(block : Block) : Nil
    block.each_observer do |observer|
      if observer.is_a?(BlockInstanceWatcher) && observer.call.same?(self) && !observer.detached?
        observer.detach
        unbind_block_from_yields(block, observer.typed_def)
      end
    end
  end

  # Types a private clone for this call after its block's type stopped
  # matching the one *typed_def* was typed against.
  def give_private_block_instance(typed_def : Def) : Nil
    rare_fields.block_instance_sharing_disabled = true
    recalculate
  end

  def raise_if_block_too_nested(block_nest)
    # When we visit this def's body, we nest. If we are nesting
    # over and over again, and there's a block, it means this will go on forever
    #
    # TODO Ideally this should check `> 1`, but the algorithm isn't precise. However,
    # manually nested blocks don't nest this deep.
    if block_nest > 15
      raise "recursive block expansion: blocks that yield are always inlined, and this call leads to an infinite inlining"
    end
  end

  def check_return_type(typed_def, typed_def_return_type, match, match_owner)
    return_type = lookup_node_type(match.context, typed_def_return_type)
    return_type = program.nil if return_type.void?
    typed_def.freeze_type = return_type
    typed_def.type = return_type if return_type.no_return? || return_type.nil_type?
  end

  def check_tuple_indexer(owner, def_name, args, arg_types)
    return unless args.size == 1

    case def_name
    when "[]"
      nilable = false
    when "[]?"
      nilable = true
    else
      return
    end

    if owner.is_a?(TupleInstanceType)
      # Check tuple indexer
      tuple_indexer_helper(args, arg_types, owner, owner, nilable) do |instance_type, index|
        instance_type.tuple_indexer(index)
      end
    elsif owner.metaclass? && (instance_type = owner.instance_type).is_a?(TupleInstanceType)
      # Check tuple metaclass indexer
      tuple_indexer_helper(args, arg_types, owner, instance_type, nilable) do |instance_type, index|
        instance_type.tuple_metaclass_indexer(index)
      end
    elsif owner.is_a?(NamedTupleInstanceType)
      # Check named tuple indexer
      named_tuple_indexer_helper(args, arg_types, owner, owner, nilable) do |instance_type, index|
        instance_type.tuple_indexer(index)
      end
    elsif owner.metaclass? && (instance_type = owner.instance_type).is_a?(NamedTupleInstanceType)
      # Check named tuple metaclass indexer
      named_tuple_indexer_helper(args, arg_types, owner, instance_type, nilable) do |instance_type, index|
        instance_type.tuple_metaclass_indexer(index)
      end
    end
  end

  def tuple_indexer_helper(args, arg_types, owner, instance_type, nilable, &)
    index = tuple_indexer_helper_index(owner, instance_type, nilable)
    return unless index

    indexer_def = yield instance_type, index
    indexer_match = Match.new(indexer_def, arg_types, MatchContext.new(owner, owner))
    Matches.new([indexer_match] of Match, true)
  end

  private def tuple_indexer_helper_index(owner, instance_type, nilable)
    arg = args.first

    # Make it work with constants too
    while arg.is_a?(Path) && (target_const = arg.target_const)
      arg = target_const.value
    end

    if arg.is_a?(NumberLiteral) && arg.kind.i32?
      index = arg.value.to_i
      index += instance_type.size if index < 0
      in_bounds = (0 <= index < instance_type.size)
      unless in_bounds
        unless nilable
          raise "index '#{arg}' out of bounds for empty tuple" if instance_type.size == 0
          raise "index out of bounds for #{owner} (#{arg} not in #{-instance_type.size}..#{instance_type.size - 1})"
        end
        index = -1
      end
    elsif arg.is_a?(RangeLiteral)
      from = arg.from
      if from.is_a?(NumberLiteral) && from.kind.i32?
        from_index = from.value.to_i
        from_index += instance_type.size if from_index < 0
        in_bounds = (0 <= from_index <= instance_type.size)
        if !in_bounds && !nilable
          raise "begin index out of bounds for #{owner} (#{from} not in #{-instance_type.size}..#{instance_type.size})"
        end
      elsif from.is_a?(Nop)
        from_index = 0
        in_bounds = true
      else
        return nil
      end

      to = arg.to
      if to.is_a?(NumberLiteral) && to.kind.i32?
        to_index = to.value.to_i
        to_index += instance_type.size if to_index < 0
        to_index = (to_index - (arg.exclusive? ? 1 : 0)).clamp(-1, instance_type.size - 1)
      elsif to.is_a?(Nop)
        to_index = instance_type.size - 1
      else
        return nil
      end

      if in_bounds
        if from_index <= to_index
          index = (from_index..to_index)
        else
          index = (0...0)
        end
      else
        index = -1
      end
    else
      return nil
    end

    index
  end

  def named_tuple_indexer_helper(args, arg_types, owner, instance_type, nilable, &)
    arg = args.first

    # Make it work with constants too
    while arg.is_a?(Path) && (target_const = arg.target_const)
      arg = target_const.value
    end

    case arg
    when SymbolLiteral, StringLiteral
      name = arg.value
      index = instance_type.name_index(name)
      if index || nilable
        indexer_def = yield instance_type, (index || -1)
        indexer_match = Match.new(indexer_def, arg_types, MatchContext.new(owner, owner))
        Matches.new([indexer_match] of Match, true)
      else
        raise "missing key '#{name}' for named tuple #{owner}"
      end
    else
      nil
    end
  end

  def replace_splats
    return unless args.any? { |arg| arg.is_a?(Splat) || arg.is_a?(DoubleSplat) }

    new_args = [] of ASTNode
    args.each_with_index do |arg, i|
      case arg
      when Splat
        arg_type = arg.type
        unless arg_type.is_a?(TupleInstanceType)
          arg.raise "BUG: splat expects a tuple, not #{arg_type}"
        end

        arg_type.tuple_types.each_with_index do |tuple_type, index|
          num = NumberLiteral.new(index)
          num.type = program.int32
          tuple_indexer = Call.new(arg.exp, "[]", num).at(arg)
          parent_visitor.prepare_call(tuple_indexer)
          tuple_indexer.recalculate
          new_args << tuple_indexer
          arg.remove_enclosing_call(self)
        end
      when DoubleSplat
        arg_type = arg.type
        unless arg_type.is_a?(NamedTupleInstanceType)
          arg.raise "BUG: double splat expects a named tuple, not #{arg_type}"
        end

        arg_type.entries.each do |entry|
          sym = SymbolLiteral.new(entry.name)
          sym.type = program.symbol
          program.symbols.add sym.value
          tuple_indexer = Call.new(arg.exp, "[]", sym).at(arg)
          parent_visitor.prepare_call(tuple_indexer)
          tuple_indexer.recalculate
          new_args << tuple_indexer
          arg.remove_enclosing_call(self)
        end
      else
        new_args << arg
      end
    end
    self.args = new_args
  end

  def replace_block_arg_with_block(block_arg)
    block_arg_type = block_arg.type
    if block_arg_type.is_a?(ProcInstanceType)
      vars = [] of Var
      args = [] of ASTNode
      block_arg_type.arg_types.map_with_index do |type, i|
        arg = Var.new("__arg#{i}").at(block_arg)
        vars << arg
        args << arg
      end
      block = Block.new(vars, Call.new(block_arg.clone, "call", args).at(block_arg)).at(block_arg)
      block.vars = self.before_vars
      self.block = block
    else
      block_arg.raise "expected a function type, not #{block_arg.type}"
    end
  end

  def lookup_super_matches(arg_types, named_args_types, with_autocast)
    if scope.is_a?(Program)
      raise "there's no superclass in this scope"
    end

    enclosing_def = enclosing_def("super")

    # TODO: do this better
    lookup = enclosing_def.owner

    case lookup
    when VirtualType
      parents = lookup.base_type.ancestors
    when NonGenericModuleType
      ancestors = parent_visitor.scope.ancestors
      index_of_ancestor = ancestors.index!(lookup)
      parents = ancestors[index_of_ancestor + 1..-1]
    when GenericModuleType
      ancestors = parent_visitor.scope.ancestors
      index_of_ancestor = ancestors.index! { |ancestor| ancestor.is_a?(GenericModuleInstanceType) && ancestor.generic_type == lookup }
      parents = ancestors[index_of_ancestor + 1..-1]
    when GenericType
      ancestors = parent_visitor.scope.ancestors
      index_of_ancestor = ancestors.index { |ancestor| ancestor.is_a?(GenericClassInstanceType) && ancestor.generic_type == lookup }
      if index_of_ancestor
        parents = ancestors[index_of_ancestor + 1..-1]
      else
        parents = ancestors
      end
    else
      parents = lookup.ancestors
    end

    in_initialize = enclosing_def.name == "initialize"

    if parents && parents.size > 0
      parents.each_with_index do |parent, i|
        if parent.lookup_first_def(enclosing_def.name, block)
          return lookup_matches_in_type(parent, arg_types, named_args_types, scope, enclosing_def.name, !in_initialize, search_in_toplevel: false, with_autocast: with_autocast)
        end
      end
      lookup_matches_in_type(parents.last, arg_types, named_args_types, scope, enclosing_def.name, !in_initialize, search_in_toplevel: false, with_autocast: with_autocast)
    else
      raise "there's no superclass in this scope"
    end
  end

  def lookup_previous_def_matches(arg_types, named_args_types, with_autocast)
    enclosing_def = enclosing_def("previous_def")

    previous_item = enclosing_def.previous
    unless previous_item
      return raise "there is no previous definition of '#{enclosing_def.name}'"
    end

    previous = previous_item.def

    signature = CallSignature.new(previous.name, arg_types, block, named_args_types)
    context = MatchContext.new(scope, scope, def_free_vars: previous.free_vars)
    match = Match.new(previous, arg_types, context, named_args_types)
    matches = Matches.new([match] of Match, true)

    unless signature.match(previous_item, context)
      raise_matches_not_found scope, previous.name, arg_types, named_args_types, matches, with_autocast: with_autocast, number_autocast: !program.has_flag?("no_number_autocast")
    end

    unless scope.is_a?(Program)
      parent_visitor.check_self_closured
    end

    typed_defs = instantiate signature, matches, scope, self_type: nil, with_autocast: with_autocast
    typed_defs.each do |typed_def|
      typed_def.next = parent_visitor.typed_def
    end
    typed_defs
  end

  def enclosing_def(context)
    fun_literal_context = parent_visitor.fun_literal_context
    if fun_literal_context.is_a?(Def)
      return fun_literal_context
    end

    untyped_def = parent_visitor.untyped_def?
    if untyped_def
      return untyped_def
    end

    raise "can't use '#{context}' outside method"
  end

  def on_new_subclass
    recalculate
  end

  # The macro this call names, looked up from *node_scope* as the compiler
  # looks up any macro call: the scope given to `with ... yield`, the
  # scope itself, `Object` for a module, the program, then the call's file.
  # *node_scope* defaults to the scope the main pass gave this call; a
  # caller that reads a body before that pass gives the body's own scope.
  def lookup_macro(node_scope : Type = scope) : Macro?
    in_macro_target(node_scope) do |target|
      result = target.lookup_macro(name, args, named_args)
      case result
      when Macro
        return result
      when Type::DefInMacroLookup
        return nil
      else
        # Check next target
      end
    end
  end

  # Yields each place a macro call written in *node_scope* is looked up
  # from, in order, until the block returns something, and returns that.
  def in_macro_target(node_scope : Type = scope, & : Type -> T) : T forall T
    if with_scope = self.with_scope
      macros = yield with_scope
      return macros if macros
    end

    node_scope = node_scope.base_type if node_scope.is_a?(VirtualType)
    # Read from the scope given, so a call the main pass has not reached
    # (it has no scope of its own yet) is looked up the same way.
    program = node_scope.program

    macros = yield node_scope

    # If the scope is a module (through its instance type), lookup in Object too
    # (so macros like `property` and others, defined in Object, work at the module level)
    if !macros && node_scope.instance_type.module?
      macros = yield program.object
    end

    macros ||= yield program

    if !macros && (location = self.location) && (filename = location.original_filename).is_a?(String) && (file_module = program.file_module?(filename))
      macros ||= yield file_module
    end

    macros
  end

  # Match the given block with the given block argument specification (&block : A, B, C -> D)
  def match_block_arg(match)
    block_arg = match.def.block_arg
    return nil, nil unless block_arg
    return nil, nil unless match.def.block_arity || match.def.uses_block_arg?

    yield_vars = nil
    block_arg_type = nil

    block = @block.not_nil!

    block_arg_restriction = block_arg.restriction

    # If the block spec is &block : A, B, C -> D, we solve the argument types
    if block_arg_restriction.is_a?(ProcNotation)
      # If there are input types, solve them and creating the yield vars
      if inputs = block_arg_restriction.inputs
        yield_types = Array(Type).new(inputs.size + 1)
        inputs.each do |input|
          if input.is_a?(Splat)
            tuple_type = lookup_node_type(match.context, input.exp)
            unless tuple_type.is_a?(TupleInstanceType)
              input.raise "expected type to be a tuple type, not #{tuple_type}"
            end
            tuple_type.tuple_types.each do |arg_type|
              MainVisitor.check_type_allowed_as_proc_argument(input, arg_type)
              yield_types << arg_type.virtual_type
            end
          else
            arg_type = lookup_node_type(match.context, input)
            MainVisitor.check_type_allowed_as_proc_argument(input, arg_type)
            yield_types << arg_type.virtual_type
          end
        end

        if splat_index = block.splat_index
          if yield_types.size < block.args.size - 1
            block.raise "too many block parameters (given #{block.args.size - 1}+, expected maximum #{yield_types.size})"
          end
          splat_range = (splat_index..splat_index - block.args.size)
          yield_types[splat_range] = program.tuple_of(yield_types[splat_range])
        end

        yield_vars = yield_types.map_with_index { |type, i| Var.new("var#{i}", type) }
      end
      output = block_arg_restriction.output
    elsif block_arg_restriction
      # Otherwise, the block spec could be something like &block : Foo, and that
      # is valid too only if Foo is an alias/typedef that refers to a FunctionType
      block_arg_restriction_type = lookup_node_type(match.context, block_arg_restriction).remove_typedef
      unless block_arg_restriction_type.is_a?(ProcInstanceType)
        if block_arg_restriction_type.is_a?(ProcType)
          block_arg_restriction.raise "can't create an instance of generic class #{block_arg_restriction_type} without specifying its type vars"
        else
          block_arg_restriction.raise "expected block type to be a function type, not #{block_arg_restriction_type}"
        end
        return nil, nil
      end

      yield_vars = block_arg_restriction_type.arg_types.map_with_index do |input, i|
        Var.new("var#{i}", input)
      end
      output = block_arg_restriction_type.return_type
      output_type = output
      output_type = program.nil if output_type.void?
    end

    if yield_vars
      # Check if tuple unpacking is needed
      yield_var_type = yield_vars.first?.try &.type.as?(TupleInstanceType)
      auto_unpack_needed = yield_vars.size == 1 &&
                           yield_var_type &&
                           block.args.size > 1 &&
                           !block.splat_index

      if auto_unpack_needed
        yield_var_type.not_nil!.tuple_types.each_with_index do |tuple_type, i|
          arg = block.args[i]?
          arg.type = tuple_type if arg
        end
      else
        yield_vars.each_with_index do |yield_var, i|
          arg = block.args[i]?
          arg.bind_to(yield_var || program.nil_var) if arg
        end
      end
    end

    # If the block is used, we convert it to a function pointer
    if match.def.uses_block_arg?
      # Create the arguments of the function literal
      if yield_vars
        if auto_unpack_needed
          fun_args = [Arg.new(program.new_temp_var_name, type: yield_vars.first.type)]
        else
          fun_args = yield_vars.map_with_index do |var, i|
            arg_name = block.args[i]?.try(&.name) || program.new_temp_var_name
            Arg.new(arg_name, type: var.type)
          end
        end
      else
        fun_args = [] of Arg
      end

      if match.def.free_var?(output)
        # Nothing, output is a free variable
      elsif output.is_a?(ASTNode) && !output.is_a?(Underscore)
        output_type = lookup_node_type?(match.context, output)
        if output_type
          output_type = program.nil if output_type.void?
          unless output_type.can_be_stored?
            output.raise "can't use #{output_type} as a block return type yet, use a more specific type"
          end
          output_type = output_type.virtual_type
        end
      end

      # Check if the call has a block arg (foo &bar). If so, we need to see if the
      # passed block has the same signature as the def's block arg. We use that
      # same ProcLiteral (bar) for this call.
      fun_literal = block.fun_literal
      unless fun_literal
        if call_block_arg = self.block_arg
          check_call_block_arg_matches_def_block_arg(call_block_arg, yield_vars)
          fun_literal = call_block_arg
        else
          # Otherwise, we create a ProcLiteral and type it
          if auto_unpack_needed
            yield_var_type = yield_var_type.not_nil!
            if block.args.size > yield_var_type.tuple_types.size
              block.raise "too many block parameters (given #{block.args.size}, expected maximum #{yield_var_type.tuple_types.size})"
            end

            unpack_exps = [] of ASTNode
            tuple_name = fun_args.first.name
            yield_var_type.tuple_types.each_with_index do |tuple_type, i|
              if arg = block.args[i]?
                call = Call.new(Var.new(tuple_name), "[]", NumberLiteral.new(i))
                unpack_exps << Assign.new(Var.new(arg.name), call)
              end
            end

            case old_body = block.body
            when Nop
              # do nothing
              new_body = old_body
            when Expressions
              # multiple statements
              new_body = old_body
              new_body.expressions[0...0] = unpack_exps
            else
              # single statement
              unpack_exps << old_body
              new_body = Expressions.new(unpack_exps)
            end

            a_def = Def.new("->", fun_args, new_body).at(block)
            a_def.captured_block = true
          else
            if block.args.size > fun_args.size
              wrong_number_of "block parameters", block.args.size, fun_args.size
            end

            a_def = Def.new("->", fun_args, block.body).at(block)
            a_def.captured_block = true
          end

          fun_literal = ProcLiteral.new(a_def).at(self)
          fun_literal.expected_return_type = output_type if output_type
          fun_literal.from_block = true
          fun_literal.force_nil = true unless output
          parent_visitor.accept_captured_block(fun_literal, block)
        end
        block.fun_literal = fun_literal
      end

      # Now check if the ProcLiteral's type (the block's type) matches the block arg specification.
      # If not, we delay it for later and compute the type based on the block arg return type, if any.
      fun_literal_type = fun_literal.type?
      if fun_literal_type
        block_arg_type = fun_literal_type
        block_type = fun_literal_type.as(ProcInstanceType).return_type
        if output
          match.context.def_free_vars = match.def.free_vars
          matched = block_type.restrict(output, match.context)
          if !matched && !void_return_type?(match.context, output)
            if output.is_a?(ASTNode) && !output.is_a?(Underscore) && block_type.no_return?
              block_type = lookup_node_type(match.context, output).virtual_type
              block.type = output_type || block_type
              block.freeze_type = output_type || block_type
              block_arg_type = program.proc_of(fun_args, block_type)
            else
              raise "expected block to return #{output}, not #{block_type}"
            end
          elsif output_type
            block.bind_to(block)
            block.type = output_type
            block.freeze_type = output_type
          end
        end
      else
        if output
          if !match.def.free_var?(output) && output.is_a?(ASTNode) && !output.is_a?(Underscore)
            output_type = lookup_node_type(match.context, output).virtual_type
            output_type = program.nil if output_type.void?
            block.type = output_type
            block.freeze_type = output_type
            block_arg_type = program.proc_of(fun_args, output_type)
          else
            cant_infer_block_return_type
          end
        else
          block.body.type = program.void
          block.type = program.void
          block_arg_type = program.proc_of(fun_args, program.void)
        end
      end

      # Because the block's type might be used as a free variable, we bind
      # ourself to the block so when its type changes we recalculate ourself.
      if output
        block.try &.remove_enclosing_call(self)
        block.try &.set_enclosing_call(self)
      end
    else
      block.accept parent_visitor

      # Similar to above: we check that the block's type matches the block arg specification,
      # and we delay it if possible.
      # If the return type is an underscore, we just ignore any return type checking.
      if output && !output.is_a?(Underscore)
        if !block.type?
          if !match.def.free_var?(output) && output.is_a?(ASTNode) && !output.is_a?(Underscore)
            begin
              lookup_node_type(match.context, output).virtual_type
            rescue ex : Crystal::CodeError
              cant_infer_block_return_type
            end
          else
            cant_infer_block_return_type
          end
        else
          block_type = block.type
          match.context.def_free_vars = match.def.free_vars
          matched = block_type.restrict(output, match.context)
          if (!matched || (matched && !block_type.implements?(matched))) && !void_return_type?(match.context, output)
            if output.is_a?(ASTNode) && !output.is_a?(Underscore) && block_type.no_return?
              begin
                block_type = lookup_node_type(match.context, output).virtual_type
              rescue ex : Crystal::CodeError
                if block_type
                  raise "couldn't match #{block_type} to #{output}", ex
                else
                  cant_infer_block_return_type
                end
              end
            else
              output_name = case output
                            when Self
                              match.context.instantiated_type
                            when Crystal::Path
                              match.context.defining_type.lookup_type_var(output, match.context.bound_free_vars)
                            else
                              output
                            end
              raise "expected block to return #{output_name}, not #{block_type}"
            end
          end

          block.freeze_type = block_type
        end
      end
    end

    {yield_vars, block_arg_type}
  end

  private def check_call_block_arg_matches_def_block_arg(call_block_arg, yield_vars)
    call_block_arg_types = call_block_arg.type.as(ProcInstanceType).arg_types
    if yield_vars
      if yield_vars.size != call_block_arg_types.size
        wrong_number_of "block argument's parameters", call_block_arg_types.size, yield_vars.size
      end

      i = 1
      yield_vars.zip(call_block_arg_types) do |yield_var, call_block_arg_type|
        if yield_var.type != call_block_arg_type
          raise "expected block argument's parameter ##{i} to be #{yield_var.type}, not #{call_block_arg_type}"
        end
        i += 1
      end
    elsif call_block_arg_types.size != 0
      wrong_number_of "block argument's parameters", call_block_arg_types.size, 0
    end
  end

  private def void_return_type?(match_context, output)
    if output.is_a?(Path)
      type = lookup_node_type(match_context, output)
    else
      type = output
    end

    type.is_a?(Type) && (type.void? || type.nil_type?)
  end

  private def cant_infer_block_return_type
    raise "can't infer block return type, try to cast the block body with `as`. See: https://crystal-lang.org/reference/syntax_and_semantics/as.html#usage-for-when-the-compiler-cant-infer-the-type-of-a-block"
  end

  private def lookup_node_type(context, node)
    bubbling_exception do
      context.defining_type.lookup_type(node, self_type: context.instantiated_type.instance_type, free_vars: context.bound_free_vars, allow_typeof: false)
    end
  end

  private def lookup_node_type?(context, node)
    context.defining_type.lookup_type?(node, self_type: context.instantiated_type.instance_type, free_vars: context.bound_free_vars, allow_typeof: false)
  end

  def bubbling_exception(&)
    yield
  rescue ex : Crystal::TopLevelMacroRaiseException
    # Sets the last frame to the method call that includes the top level macro raise re-raised within `SemanticVisitor#eval_macro`.
    # The first frame will be the actual actual `#raise` method call.
    ex.inner = Crystal::MacroRaiseException.for_node self, ex.message

    ::raise ex
  rescue ex : Crystal::MacroRaiseException
    # Raise another exception on this node, keeping the original as the inner exception.
    # This will insert this node into the trace as the new first frame.
    self.raise ex.message, ex, exception_type: Crystal::MacroRaiseException
  rescue ex : Crystal::CodeError
    if @obj && name == "initialize"
      # Avoid putting 'initialize' in the error trace
      # because it's most likely that this is happening
      # inside a generated 'new' method
      ::raise ex
    else
      msg = String.build do |io|
        io << "instantiating '"
        signature(io)
        io << "'"
      end
      raise msg, ex
    end
  end

  def obj_and_args_types_set?
    obj = @obj
    block_arg = self.block_arg
    named_args = self.named_args

    return false unless args.all? &.type?
    return false if obj && !obj.type?
    return false if block_arg && !block_arg.type?
    return false if named_args && named_args.any? { |arg| !arg.value.type? }

    true
  end

  def prepare_typed_def_with_args(untyped_def, owner, self_type, arg_types, block_arg_type, named_args_types)
    original_untyped_def = untyped_def

    # If there's an argument count mismatch, or we have a splat, or a double splat, or there are
    # named arguments, we create another def that sets ups everything for the real call.
    if arg_types.size != untyped_def.args.size || untyped_def.splat_index || named_args_types || untyped_def.double_splat
      named_args_names = named_args_types.try &.map &.name

      # We expand new in a different way, because default arguments need to be solved at the instance level,
      # not at the class level. So we simply create a `new` that simply forwards all arguments to the `initialize`
      # call (first allocating an object, and later hooking it to the GC finalizer if needed): the `initialize`
      # method will set up default values and repack splats if needed.
      if untyped_def.new?
        untyped_def = untyped_def.expand_new_default_arguments(self_type.instance_type, arg_types.size, named_args_names)
      else
        untyped_def = untyped_def.expand_default_arguments(program, arg_types.size, named_args_names)
      end

      # This is the case of Proc#call(*args), but could be applied to any primitive really
      body = original_untyped_def.body
      untyped_def.body = body.clone if body.is_a?(Primitive)
    end

    typed_def = untyped_def.clone
    typed_def.share_signature_nodes_with(untyped_def)
    typed_def.owner = owner
    typed_def.original_owner = untyped_def.owner

    if body = typed_def.body
      typed_def.bind_to body
    end

    args = MetaVars.new

    if self_type
      args["self"] = MetaVar.new("self", self_type)
    end

    strict_check = body.is_a?(Primitive) && body.name.in?("proc_call", "pointer_set")

    arg_types.each_index do |index|
      arg = typed_def.args[index]
      type = arg_types[index]
      var = MetaVar.new(arg.name, type).at(arg)
      var.bind_to(var)
      args[arg.name] = var

      if strict_check
        case body.as(Primitive).name
        when "proc_call"
          owner = owner.as(ProcInstanceType)
          proc_arg_type = owner.arg_types[index]
          unless type.implements?(proc_arg_type)
            self.args[index].raise "type must be #{proc_arg_type}, not #{type}"
          end
        when "pointer_set"
          owner = owner.remove_typedef.as(PointerInstanceType)
          pointer_type = owner.var.type
          unless (type.nil_type? && pointer_type.void?) || type.implements?(pointer_type)
            self.args[index].raise "type must be #{pointer_type}, not #{type}"
          end
        end
      end

      arg.type = type
    end

    # Fill magic constants (__LINE__, __FILE__, __DIR__)
    named_args_size = named_args_types.try(&.size) || 0
    (arg_types.size + named_args_size).upto(typed_def.args.size - 1) do |index|
      arg = typed_def.args[index]
      default_value = arg.default_value.as(MagicConstant)
      case default_value.name
      when .magic_line?, .magic_end_line?
        type = program.int32
      when .magic_file?, .magic_dir?
        type = program.string
      else
        default_value.raise "BUG: unknown magic constant: #{default_value.name}"
      end
      var = MetaVar.new(arg.name, type).at(arg)
      var.bind_to(var)
      args[arg.name] = var
      arg.type = type
    end

    named_args_types.try &.each do |named_arg|
      arg = typed_def.args.find! { |arg| arg.external_name == named_arg.name }

      type = named_arg.type
      var = MetaVar.new(arg.name, type)
      var.bind_to(var)

      args[arg.name] = var
      arg.type = type
    end

    fun_literal = @block.try &.fun_literal
    if fun_literal && block_arg_type
      block_arg = untyped_def.block_arg.not_nil!
      var = MetaVar.new(block_arg.name, block_arg_type)
      args[block_arg.name] = var

      typed_def.block_arg.not_nil!.type = block_arg_type
    end

    {typed_def, args}
  end

  def attach_subclass_observer(type : Type)
    if subclass_notifier = self.subclass_notifier
      # If the new notifier is a subtype of (or equal to) the current one,
      # keep observing the wider type. Migrating to the narrower type would
      # stop us from being woken when sibling subtypes are later added to
      # the wider one — leaving the dispatch table stale (#16947).
      return if type.implements?(subclass_notifier)
      subclass_notifier.as(SubclassObservable).remove_subclass_observer(self)
    end

    type.as(SubclassObservable).add_subclass_observer(self)
    self.subclass_notifier = type
  end

  def super?
    !obj && name == "super"
  end

  def previous_def?
    !obj && name == "previous_def"
  end
end
