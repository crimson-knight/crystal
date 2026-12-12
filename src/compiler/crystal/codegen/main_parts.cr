require "./codegen"

class Crystal::CodeGenVisitor
  # Top-level code in parts of its own.
  #
  # The program's top-level code is one function, `__crystal_main`, in the
  # main module, with every block it passes inlined. In an Amber app of 300
  # resources `config/routes.cr` alone makes it 294,000 lines of IR (every
  # route of every `routes` block), which `-O3` compiles in 70 to 100 s,
  # serially, in every clean build and after every edit of the routes.
  #
  # With one module per type, a long block body or file body of top-level
  # code goes to functions of their own, each in a module of its own (a
  # *part*), called in order from where the code was. A part is a run of
  # whole statements, so the code of a statement is the code it had in the
  # main function. Where one part ends is decided by the statements
  # themselves (`Plan`): one statement more or less moves the end of one
  # part, not of every part after it, and a part's name comes from its
  # statements. An edit of one route then changes one part, the parts
  # whose lines moved get their objects' lines patched like the main
  # module's (`LinePatch::MainModule`), and a clean build compiles the parts
  # in parallel.
  #
  # A part receives the variables of the enclosing scope it uses: by
  # pointer, or by value for the ones the code generator holds as values
  # (`self` and the receiver of `with ... yield`). A variable declared in
  # the scope that only one part uses is that part's own. Statements that
  # cannot leave the function they are in stay where they are: control
  # flow out of the scope (`return`, `break`, `next`, `yield`), constant,
  # class variable and global assignments (those are defined by the main
  # module), type and file bodies, and closures.
  #
  # In multi-module builds, each part goes to a module of its own; in
  # single-module builds (including `--release`), each part is an internal
  # `noinline` function in the main module so LLVM optimizes the parts
  # independently and release partitioning can spread them across threads.
  # Only for targets whose top-level code needs nothing of the main
  # function's (no Windows, no WebAssembly).
  # `CRYSTAL_MAIN_PARTS=0` turns parts off; `CRYSTAL_MAIN_PART_NODES` sets
  # the size of a part in AST nodes, for measuring;
  # `CRYSTAL_MAIN_PARTS_STATS=1` prints each plan to standard error.
  module MainParts
    # The module (and function) names of parts start with this.
    NAME_PREFIX = "~main~"

    # The usual size of a part, in AST nodes of its statements.
    DEFAULT_PART_NODE_COUNT = 4_000

    # A body this many times the size of a part or larger is split.
    SPLIT_FACTOR = 2

    # A run of statements smaller than the size of a part divided by this
    # stays in the function it is in.
    MINIMUM_PART_DIVISOR = 8

    # The smallest size of a part `CRYSTAL_MAIN_PART_NODES` can set.
    SMALLEST_PART_NODE_COUNT = 50

    # A part ends after a statement with this probability per node of the
    # statement out of `PART_NODE_COUNT` (see `Plan`). Out of this many.
    BOUNDARY_SCALE = 1 << 20

    # A part is never larger than this many times the usual size, unless
    # one statement is.
    MAXIMUM_FACTOR = 4

    # Nodes of a statement that make up the key of its part's name.
    HEAD_NODE_LIMIT = 64

    def self.part_module_name?(name : String) : Bool
      name.starts_with?(NAME_PREFIX)
    end

    def self.enabled? : Bool
      ENV["CRYSTAL_MAIN_PARTS"]? != "0"
    end

    def self.part_node_count : Int32
      ENV["CRYSTAL_MAIN_PART_NODES"]?.try(&.to_i?).try(&.clamp(SMALLEST_PART_NODE_COUNT..)) || DEFAULT_PART_NODE_COUNT
    end

    # What one statement holds: its size, the variables it names outside
    # the procs it creates, and why it must stay where it is, if it must.
    class Scan < Visitor
      getter node_count = 0
      getter var_names = Set(String).new
      getter address_taken_var_names = Set(String).new
      getter? uses_special_vars = false
      getter blocker : String?
      @proc_depth = 0

      def visit(node : ASTNode) : Bool
        @node_count += 1
        true
      end

      def visit(node : Var) : Bool
        @node_count += 1
        if @proc_depth == 0
          @var_names << node.name
          @uses_special_vars = true if node.special_var?
        end
        true
      end

      # Records special-variable reads (`$~`, `$?`) represented as `Global`
      # nodes at top-level proc depth.
      def visit(node : Global) : Bool
        @node_count += 1
        if @proc_depth == 0 && node.name.starts_with?('$')
          @var_names << node.name
          @uses_special_vars = true
        end
        true
      end

      # Records locals whose address is taken via `pointerof(x)` or
      # `pointerof(x.@field)` at top-level proc depth so they remain in the
      # enclosing function's stack frame.
      def visit(node : PointerOf) : Bool
        @node_count += 1
        if @proc_depth == 0
          target = node.exp
          while target.is_a?(ReadInstanceVar)
            target = target.obj
          end
          @address_taken_var_names << target.name if target.is_a?(Var)
        end
        true
      end

      # Records locals passed via `out x` at top-level proc depth so their
      # stack storage outlives the outlined part.
      def visit(node : Out) : Bool
        @node_count += 1
        if @proc_depth == 0 && (exp = node.exp).is_a?(Var)
          @address_taken_var_names << exp.name
        end
        true
      end

      # Records implicit special variables (`$~`, `$?`) written by callees at
      # top-level proc depth so outlined parts receive their storage pointers.
      def visit(node : Call) : Bool
        @node_count += 1
        if @proc_depth == 0
          node.target_defs.try &.each do |target_def|
            target_def.special_vars.try do |special_vars|
              @var_names.concat(special_vars)
              @uses_special_vars = true unless special_vars.empty?
            end
          end
        end
        true
      end

      def visit(node : Return | Break | Next | Yield) : Bool
        @node_count += 1
        block "#{node.class.name.downcase}" if @proc_depth == 0
        true
      end

      def visit(node : Assign) : Bool
        @node_count += 1
        block "assigns #{node.target}" if node.target.is_a?(Path | ClassVar | Global)
        true
      end

      def visit(node : OpAssign) : Bool
        @node_count += 1
        block "assigns #{node.target}" if node.target.is_a?(Path | ClassVar | Global)
        true
      end

      def visit(node : TypeDeclaration) : Bool
        @node_count += 1
        block "declares #{node.var}" if node.var.is_a?(ClassVar | Global)
        true
      end

      def visit(node : ClassDef | ModuleDef | EnumDef | LibDef | FunDef | FileNode | Primitive) : Bool
        block "#{node.class.name.downcase}"
        false
      end

      def visit(node : Def) : Bool
        block "def with hooks" if node.hook_expansions
        false
      end

      def visit(node : ProcLiteral) : Bool
        @node_count += 1
        block "closure" if node.def.closure?
        @proc_depth += 1
        true
      end

      def end_visit(node : ProcLiteral) : Nil
        @proc_depth -= 1
      end

      def visit(node : Block) : Bool
        @node_count += 1
        if fun_literal = node.fun_literal
          block "closure" if fun_literal.as?(ProcLiteral).try(&.def.closure?)
          @proc_depth += 1
        end
        true
      end

      def end_visit(node : Block) : Nil
        @proc_depth -= 1 if node.fun_literal
      end

      private def block(reason : String) : Nil
        @blocker ||= reason
      end
    end

    # The key of a statement's part name and of where parts end: the first
    # nodes of the statement, without the bodies of the blocks and procs it
    # passes (an edit inside a block leaves the name of the part that holds
    # the call as it was), without positions, and with made-up variable
    # names (`__temp_12`) in order of appearance.
    class Head < Visitor
      @hasher = IrSkip::Hasher.new
      @count = 0
      @made_up_names = [] of String

      def digest : IrSkip::Digest
        @hasher.digest
      end

      def visit(node : ASTNode) : Bool
        return false if @count >= HEAD_NODE_LIMIT
        @count += 1
        @hasher.mix(node.class.name)
        case node
        when Var
          mix_name(node.name)
        when Call
          @hasher.mix(node.name)
        when StringLiteral, SymbolLiteral, NumberLiteral, CharLiteral
          @hasher.mix(node.to_s)
        when Path
          @hasher.mix(node.names.join("::"))
        when Block, ProcLiteral
          return false
        end
        true
      end

      private def mix_name(name : String) : Nil
        if name.starts_with?("__temp_") || name.starts_with?("__arg")
          index = @made_up_names.index(name) || (@made_up_names << name; @made_up_names.size - 1)
          @hasher.mix("~#{index}")
        else
          @hasher.mix(name)
        end
      end
    end

    # One run of statements: in a part of its own, or left where it is.
    class Group
      getter list_of_indexes = [] of Int32
      getter var_names = Set(String).new
      getter address_taken_var_names = Set(String).new
      property node_count = 0
      property? outlined = false
      @hasher = IrSkip::Hasher.new

      # The key of the part's name: the heads of all its statements. Two
      # parts have one only when their statements start the same way.
      def head : IrSkip::Digest
        @hasher.digest
      end

      def add(index : Int32, head : IrSkip::Digest, scan : Scan) : Nil
        @list_of_indexes << index
        @hasher.mix(head)
        @var_names.concat(scan.var_names)
        @address_taken_var_names.concat(scan.address_taken_var_names)
        @node_count += scan.node_count
      end
    end

    # How a body is cut into parts. A part ends after a statement with a
    # probability that grows with the statement's size, decided by the
    # statement's `Head`: the same statements end the same parts, whatever
    # comes before them.
    class Plan
      getter list_of_groups = [] of Group

      def self.build?(statements : Array(ASTNode), part_node_count : Int32, *, in_block_context : Bool = false) : Plan?
        return nil if statements.size < 2

        list_of_scans = statements.map do |statement|
          scan = Scan.new
          statement.accept scan
          scan
        end
        # Never outline a region inside a yielding method's block context when
        # it touches `$~` or `$?`, because assignments there must also propagate
        # to the yielding method's caller via `context.block_context`.
        return nil if in_block_context && list_of_scans.any?(&.uses_special_vars?)
        total = list_of_scans.sum(0_i64, &.node_count.to_i64)
        return nil if total < part_node_count.to_i64 * SPLIT_FACTOR

        plan = new
        current = nil.as(Group?)
        last_index = statements.size - 1
        statements.each_with_index do |statement, index|
          scan = list_of_scans[index]
          # The last statement may give the body's value: it stays.
          outlinable = index != last_index && scan.blocker.nil?
          head = Head.new.tap { |visitor| statement.accept visitor }.digest
          if !outlinable || scan.node_count >= part_node_count
            plan.close(current, part_node_count)
            current = nil
          end
          group = current ||= Group.new
          group.add(index, head, scan)
          group.outlined = outlinable
          if !outlinable || ends_part?(head, scan.node_count, group.node_count, part_node_count)
            plan.close(group, part_node_count)
            current = nil
          end
        end
        plan.close(current, part_node_count)
        if ENV["CRYSTAL_MAIN_PARTS_STATS"]? == "1"
          list_of_texts = plan.list_of_groups.map { |group| "#{group.outlined? ? "P" : "i"}#{group.list_of_indexes.size}/#{group.node_count}" }
          list_of_blockers = list_of_scans.compact_map(&.blocker).uniq
          STDERR.puts "main parts plan: #{statements.size} statements, #{total} nodes: #{list_of_texts.join(" ")} #{list_of_blockers}"
        end
        plan.list_of_groups.any?(&.outlined?) ? plan : nil
      end

      private def self.ends_part?(head : IrSkip::Digest, statement_node_count : Int32, group_node_count : Int32, part_node_count : Int32) : Bool
        return true if group_node_count.to_i64 >= part_node_count.to_i64 * MAXIMUM_FACTOR
        threshold = BOUNDARY_SCALE.to_u64 * statement_node_count // part_node_count
        head.first % BOUNDARY_SCALE < threshold
      end

      def close(group : Group?, part_node_count : Int32) : Nil
        return unless group
        group.outlined = false if group.outlined? && group.node_count < part_node_count // MINIMUM_PART_DIVISOR
        @list_of_groups << group
      end
    end
  end

  # The functions of the parts made so far (by address), and how many parts
  # have each name key.
  @main_part_fun_addresses = Set(UInt64).new
  @main_part_name_counts = Hash(String, Int32).new(0)
  getter main_part_count = 0

  # Accepts *body*, the body of the scope *owner* (a block or a file) whose
  # variables are *scope_vars*, in parts when it is top-level code that is
  # large enough (see `MainParts`).
  private def accept_scope_body(body : ASTNode, scope_vars : MetaVars?, owner, list_of_arg_names : Array(String)) : Nil
    if body.is_a?(Expressions) && main_parts_apply?
      if plan = MainParts::Plan.build?(body.expressions, MainParts.part_node_count, in_block_context: !context.block_context?.nil?)
        accept_in_parts(body, plan, scope_vars, owner, list_of_arg_names)
        return
      end
    end
    accept body
  end

  private def main_parts_apply? : Bool
    return false unless MainParts.enabled?
    return false if @program.has_flag?("windows") || @program.has_flag?("wasm32")

    fun_address = context.fun.to_unsafe.address
    context.fun == @main || @main_part_fun_addresses.includes?(fun_address)
  end

  private def accept_in_parts(body : Expressions, plan : MainParts::Plan, scope_vars : MetaVars?, owner, list_of_arg_names : Array(String)) : Nil
    statements = body.expressions
    locals_by_group = local_vars_by_group(plan, scope_vars, owner, list_of_arg_names)
    index_key = main_part_index_key(owner)
    index_call_site = owner.is_a?(Block) ? owner.call : nil

    old_needs_value = @needs_value
    last_index = statements.size - 1
    list_of_groups = plan.list_of_groups
    group_index = 0
    while group_index < list_of_groups.size
      break if @builder.end
      group = list_of_groups[group_index]

      # A run of parts is called from an index part of its own (see
      # `codegen_main_part_index`).
      run_end = group_index
      if group.outlined?
        while list_of_groups[run_end + 1]?.try(&.outlined?)
          run_end += 1
        end
      end
      if run_end > group_index && codegen_main_part_index(statements, list_of_groups, group_index..run_end, locals_by_group, index_key, index_call_site)
        group_index = run_end + 1
        next
      end

      if group.outlined? && codegen_main_part(statements, group, locals_by_group[group_index]? || ([] of MetaVar))
        group_index += 1
        next
      end
      group.list_of_indexes.each do |index|
        @needs_value = old_needs_value && index == last_index
        accept statements[index]
      end
      group_index += 1
    end
    @needs_value = old_needs_value
  end

  # The key of the index part names of a scope: the call whose block the
  # body is (without its block), or the file. Neither changes when a
  # statement of the body is added, removed or edited.
  private def main_part_index_key(owner) : String
    hasher = IrSkip::Hasher.new
    if owner.is_a?(Block) && (call = owner.call)
      head = MainParts::Head.new
      call.accept head
      hasher.mix(head.digest)
    else
      hasher.mix(owner.to_s)
    end
    hasher.digest.to_s
  end

  # Calls the parts of the groups *range* of *list_of_groups* from a part of
  # their own, the *index*, and calls the index. A part's name comes from its
  # statements, so a statement added or removed renames one part, and the
  # function that calls the parts changes with it: as the main function, a
  # routes edit compiled the whole main module again (11 s at -O3 in an
  # Amber app of 300 resources). The index holds only the calls, and its
  # name comes from the scope (`main_part_index_key`). The call to it is
  # placed at *call_site* (the call whose block the body is), not at its
  # first statement, so a statement added at the top leaves no position of
  # the calling function on an edited line. Returns false, generating
  # nothing, when a variable cannot be passed.
  private def codegen_main_part_index(statements : Array(ASTNode), list_of_groups : Array(MainParts::Group), range : Range(Int32, Int32), locals_by_group : Hash(Int32, Array(MetaVar)), index_key : String, call_site : ASTNode?) : Bool
    names = Set(String).new
    range.each do |group_index|
      local_names = (locals_by_group[group_index]? || [] of MetaVar).map(&.name)
      list_of_groups[group_index].var_names.each do |name|
        names << name if context.vars.has_key?(name) && !local_names.includes?(name)
      end
    end
    list_of_passed, list_of_void_names = main_part_params(names.to_a) || return false

    key = "index~#{index_key}"
    turn = (@main_part_name_counts[key] += 1)
    name = turn == 1 ? "#{MainParts::NAME_PREFIX}#{key}" : "#{MainParts::NAME_PREFIX}#{key}~#{turn}"
    first_statement = statements[list_of_groups[range.begin].list_of_indexes.first]

    codegen_main_part_function(name, first_statement, list_of_passed, list_of_void_names, call_site || first_statement) do
      range.each do |group_index|
        break if @builder.end
        group = list_of_groups[group_index]
        next if codegen_main_part(statements, group, locals_by_group[group_index]? || ([] of MetaVar))
        group.list_of_indexes.each do |index|
          break if @builder.end
          accept statements[index]
        end
      end
    end
    true
  end

  # The variables declared in the scope that only one part names, by the
  # index of that part's group. Variables whose address is taken (`pointerof`,
  # `out`) or whose stack storage may be passed by pointer (`passed_by_value?`,
  # such as structs and `StaticArray`) stay in the enclosing function so their
  # storage outlives the outlined part.
  private def local_vars_by_group(plan : MainParts::Plan, scope_vars : MetaVars?, owner, list_of_arg_names : Array(String)) : Hash(Int32, Array(MetaVar))
    locals_by_group = {} of Int32 => Array(MetaVar)
    return locals_by_group unless scope_vars

    group_index_by_name = {} of String => Int32
    shared_names = Set(String).new
    plan.list_of_groups.each_with_index do |group, group_index|
      shared_names.concat(group.address_taken_var_names)
      group.var_names.each do |name|
        if !group.outlined?
          shared_names << name
        elsif (seen = group_index_by_name[name]?) && seen != group_index
          shared_names << name
        else
          group_index_by_name[name] = group_index
        end
      end
    end

    group_index_by_name.each do |name, group_index|
      next if shared_names.includes?(name) || list_of_arg_names.includes?(name)
      var = scope_vars[name]?
      next unless var && var.belongs_to?(owner) && !var.closured? && !var.special_var?
      next unless (var_type = var.type?) && !var_type.passed_by_value?
      (locals_by_group[group_index] ||= [] of MetaVar) << var
    end
    locals_by_group
  end

  # The kind of LLVM value a variable of the enclosing scope is passed to a
  # part as, or `nil` when it cannot be.
  private def main_part_param_type(var : LLVMVar, llvm_context : LLVM::Context) : LLVM::Type?
    value_type = var.pointer.type
    case value_type.kind
    when .pointer?
      llvm_context.pointer
    when .integer?
      llvm_context.int(value_type.int_width)
    else
      nil
    end
  end

  # The variables of the enclosing scope named *names*, plus `self`, the
  # `with ... yield` receiver, and any special variables (`$~`, `$?`) in scope,
  # as a part receives them: passed, or void. `nil` when one cannot be passed.
  private def main_part_params(names : Array(String)) : {Array({String, LLVMVar}), Array(String)}?
    list_of_passed = [] of {String, LLVMVar}
    list_of_void_names = [] of String
    names << "self" if context.vars.has_key?("self")
    names << "%scope" if context.vars.has_key?("%scope")
    context.vars.each_key do |var_name|
      names << var_name if var_name.starts_with?('$')
    end
    names.uniq!.sort!
    names.each do |name|
      var = context.vars[name]
      if var.type.void?
        list_of_void_names << name
      elsif main_part_param_type(var, llvm_context)
        list_of_passed << {name, var}
      else
        return nil
      end
    end
    {list_of_passed, list_of_void_names}
  end

  # Generates the statements of *group* as a part, and calls it. Returns
  # false, generating nothing, when a variable cannot be passed.
  private def codegen_main_part(statements : Array(ASTNode), group : MainParts::Group, locals : Array(MetaVar)) : Bool
    local_names = locals.map(&.name).to_set
    names = group.var_names.select { |name| context.vars.has_key?(name) && !local_names.includes?(name) }
    list_of_passed, list_of_void_names = main_part_params(names) || return false

    key = group.head.to_s
    turn = (@main_part_name_counts[key] += 1)
    name = turn == 1 ? "#{MainParts::NAME_PREFIX}#{key}" : "#{MainParts::NAME_PREFIX}#{key}~#{turn}"
    first_statement = statements[group.list_of_indexes.first]

    codegen_main_part_function(name, first_statement, list_of_passed, list_of_void_names, first_statement) do
      unless locals.empty?
        local_vars = MetaVars.new
        locals.each { |var| local_vars[var.name] = var }
        alloca_non_closured_vars local_vars, locals.first.context
        locals.each do |var|
          next unless bound_to_mod_nil?(var)
          next unless local_var = context.vars[var.name]?
          assign local_var.pointer, local_var.type, @program.nil, llvm_nil
        end
      end

      group.list_of_indexes.each do |index|
        break if @builder.end
        accept statements[index]
      end
    end
    true
  end

  # Generates a part named *name* that receives *list_of_passed* and whose
  # body the block generates, and calls it where the builder is, at the
  # position of *call_site*. In multi-module builds each part goes into a
  # module of its own; in single-module builds it is emitted as an `internal`
  # `noinline` function in the main module.
  private def codegen_main_part_function(name : String, first_statement : ASTNode, list_of_passed : Array({String, LLVMVar}), list_of_void_names : Array(String), call_site : ASTNode, &) : Nil
    location = first_statement.location

    if @single_module
      module_info = @main_module_info
    else
      llvm_mod, llvm_typer = new_module_and_typer(name)
      module_info = ModuleInfo.new(name, llvm_mod, llvm_typer)
      module_info.builder = new_builder(module_info)
      module_info.pin_count = 1
      @modules[name] = module_info
    end
    @main_part_count += 1

    ended = false
    in_module(module_info) do
      with_cloned_context do
        context.return_phi = nil
        context.break_phi = nil
        context.next_phi = nil
        context.while_block = nil
        context.block_context = nil
        context.reset_closure

        list_of_param_types = list_of_passed.map { |(_, var)| main_part_param_type(var, llvm_context).not_nil! }
        fun_type = LLVM::Type.function(list_of_param_types, llvm_context.void)
        typed_fun = add_typed_fun(module_info, name, fun_type)
        func = typed_fun.func
        if @single_module
          func.linkage = LLVM::Linkage::Internal
          func.add_attribute LLVM::Attribute::NoInline
        end
        @main_part_fun_addresses << func.to_unsafe.address
        context.fun = func
        context.fun_type = fun_type
        {% if LibLLVM::IS_LT_150 %}
          func.add_attribute LLVM::Attribute::UWTable
        {% else %}
          func.add_attribute LLVM::Attribute::UWTable, value: @program.has_flag?("aarch64") ? LLVM::UWTableKind::Sync : LLVM::UWTableKind::Async
        {% end %}
        if @frame_pointers.always?
          func.add_attribute "frame-pointer", value: "all"
        elsif @program.has_flag?("darwin") || @program.has_flag?("solaris")
          func.add_target_dependent_attribute "frame-pointer", "all"
        elsif @frame_pointers.non_leaf?
          func.add_attribute "frame-pointer", value: "non-leaf"
        end

        unless @debug.none?
          emit_fun_debug_metadata(func, name, location.try(&.expanded_location), is_optimized: !@debug.variables?)
        end
        new_entry_block
        set_current_debug_location first_statement if @debug.line_numbers?

        context.vars = LLVMVars.new
        list_of_passed.each_with_index do |(var_name, var), index|
          context.vars[var_name] = LLVMVar.new(func.params[index], var.type, var.already_loaded, debug_variable_created: true)
        end
        list_of_void_names.each do |var_name|
          context.vars[var_name] = LLVMVar.new(llvm_nil, @program.void)
        end

        @needs_value = false
        yield
        ended = @builder.end
        ret unless ended
        br_from_alloca_to_entry
      end
    end

    set_current_debug_location call_site if @debug.line_numbers?
    parent_fun_type = LLVM::Type.function(list_of_passed.map { |(_, var)| main_part_param_type(var, llvm_context).not_nil! }, llvm_context.void)
    callee = typed_fun?(@module_info, name) || add_typed_fun(@module_info, name, parent_fun_type)
    args = list_of_passed.map { |(_, var)| var.pointer }
    if rescue_block = @rescue_block
      invoke_out_block = new_block "invoke_out"
      invoke callee, args, invoke_out_block, rescue_block
      position_at_end invoke_out_block
    else
      call callee, args
    end
    unreachable if ended
    @last = llvm_nil
  end
end
