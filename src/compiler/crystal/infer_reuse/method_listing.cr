class Fiber
  # :nodoc:
  # Holds the innermost macro evaluation's record on this fiber only.
  property crystal_macro_body_reads : Crystal::InferReuse::SourceRecord?
end

class Crystal::Def
  # Records actual body access, including a method reached through a call
  # argument, a constant, a container or an implicit macro variable.
  @[Override]
  def body : ASTNode
    if record = Fiber.current.crystal_macro_body_reads
      record.note_body_read(self, "body", location)
    end
    previous_def
  end

  # A method with a recorded hook must repeat the declaration pass even
  # when the hook only used its name or returned an empty expansion.
  def body_independent_of_hooks? : Bool
    hook_expansions.nil?
  end

  # Keep the real declaration in the type's method table. A macro sees a
  # shallow copy of the same class with its own slot for the lazy source.
  def for_macro_listing(record : InferReuse::SourceRecord) : Def
    dup.with_listed_body(InferReuse::ListedBody.new(self, record))
  end

  protected def with_listed_body(source : InferReuse::ListedBody) : Def
    @rare_fields = @rare_fields.try(&.dup)
    drop_body(source)
    self
  end
end

module Crystal::InferReuse
  # Selects the consumer of method bodies for this evaluation. A nested
  # compiler can use a distinct record or run with recording disabled.
  def self.with_macro_body_reads(record : SourceRecord?, & : -> T) : T forall T
    fiber = Fiber.current
    previous = fiber.crystal_macro_body_reads
    begin
      fiber.crystal_macro_body_reads = record
      yield
    ensure
      fiber.crystal_macro_body_reads = previous
    end
  end

  # Def#body materializes this on the first read, including reads by
  # printing, cloning, visiting, comparing and hashing nested containers.
  # Reading a name or signature leaves the source and the record alone.
  class ListedBody < LazyDefBody
    getter original : Def

    def initialize(@original : Def, @record : SourceRecord)
    end

    @[Override]
    def body_for(a_def : Def) : ASTNode
      # The copy may outlive the expansion that supplied it.
      InferReuse.with_macro_body_reads(@record) { @original.body }
    end
  end

  # The history needs the identity of each declaration for the next edit.
  # Both the initial expansion and a replay observe the same body getter.
  def self.methods_for_macro(program : Program, type : Type, kind : String, & : -> ArrayLiteral) : ArrayLiteral
    record = program.infer_reuse_record || return yield
    list_of_defs = if replay = record.method_list_replay
                     replay.methods(type, kind)
                   else
                     result = yield
                     declarations = result.elements.compact_map(&.as?(Def))
                     if declarations.size != result.elements.size
                       record.block("a macro listed a non-method for #{type}")
                       return result
                     end
                     record.add_method_list_read(MethodListRead.new(type, kind, declarations, nil, false))
                     declarations
                   end
    ArrayLiteral.map(list_of_defs) { |entry| entry.for_macro_listing(record) }
  end

  # `TypeNode#has_method?` for a macro, like `.methods_for_macro`.
  def self.has_method_for_macro(program : Program, type : Type, name : String, & : -> BoolLiteral) : BoolLiteral
    record = program.infer_reuse_record || return yield
    if replay = record.method_list_replay
      return BoolLiteral.new(replay.has_method?(type, name))
    end
    result = yield
    record.add_method_list_read(MethodListRead.new(type, "has_method?", [] of Def, name, result.value))
    result
  end

  # What one macro read of a type's methods returned: `methods` and
  # `all_methods` give the methods themselves, `has_method?` a name and its
  # answer.
  record MethodListRead, type : Type, kind : String, list_of_defs : Array(Def), name : String?, answer : Bool

  # A macro expansion that read lists of methods, with what it produced and
  # how to run it again (`#rerun`). A build server that adds or removes a
  # method runs it again with each read answered as the original build
  # would have answered it with the edit (`MethodListReplay`), and reuses the
  # kept program only when the text it produces is the same.
  class MethodListExpansion
    getter list_of_reads = [] of MethodListRead
    property output : String? = nil
    # Where the macro code was written. For a hook the virtual file records
    # the trigger, which determines which declarations were visible.
    getter site : Location?
    # Whether the expansion ran during type inference, when every method of
    # the program was declared.
    getter? after_top_level : Bool

    def initialize(@site, @after_top_level, @rerun : MacroRerun)
    end

    def rerun : String
      @rerun.run
    end

    # Fresh variable names a macro writes (`%name`), which differ on each run.
    FRESH_NAME = /__temp_(?:[0-9a-f]{8}_)?\d+/

    # The file the expansion's output was parsed as, once it was parsed.
    property virtual_file : VirtualFile? = nil

    # Compares two outputs of this expansion. Returns the shift that takes
    # the lines of *before* to those of *after* when both are the same
    # program. When the expansion can generate fresh variable names, number
    # them in the order they first appear. Otherwise every name is data.
    # Differences in blank lines require both texts to parse to the same
    # nodes. Returns `nil` for a change to the program.
    def self.compare(program : Program, before : String, after : String, *, can_generate_names : Bool = true) : Location::LineShift?
      canonical_before = can_generate_names ? canonical(before) : before
      canonical_after = can_generate_names ? canonical(after) : after
      return Location::LineShift.new([{1, 0}]) if canonical_before == canonical_after

      list_of_before = canonical_before.lines
      list_of_after = canonical_after.lines
      return nil unless list_of_before.reject(&.blank?) == list_of_after.reject(&.blank?)
      parsed_before = parsed(program, canonical_before) || return nil
      parsed_after = parsed(program, canonical_after) || return nil
      return nil unless parsed_before == parsed_after

      list_of_steps = [{1, 0}]
      after_index = 0
      list_of_before.each_with_index do |line, before_index|
        next if line.blank?
        while list_of_after[after_index].blank?
          after_index += 1
        end
        offset = after_index - before_index
        list_of_steps << {before_index + 1, offset} unless list_of_steps.last[1] == offset
        after_index += 1
      end
      Location::LineShift.new(list_of_steps)
    end

    # The nodes *text* parses to, or `nil` when it does not parse on its own.
    # Nodes compare equal without their locations, so blank lines between
    # them do not count.
    private def self.parsed(program : Program, text : String) : ASTNode?
      program.new_parser(text).parse
    rescue CodeError
      nil
    end

    private def self.canonical(text : String) : String
      number_by_name = {} of String => Int32
      text.gsub(FRESH_NAME) { |name| "__fresh_#{number_by_name[name] ||= number_by_name.size}" }
    end
  end

  # How to run one macro expansion again: what `Program#expand_macro` got.
  # It is data rather than a block so that a type-inference snapshot
  # (`InferPersist`) can hold it.
  class MacroRerun
    def initialize(@program : Program, @a_macro : Macro?, @call : Call?, @node : ASTNode?, @scope : Type,
                   @path_lookup : Type?, @free_vars : Hash(String, TypeVar)?, @a_def : Def?)
    end

    # Expands the macro again and returns its text.
    def run : String
      a_macro = @a_macro
      call = @call
      if a_macro && call
        check_repeatable(a_macro.body)
        @program.expand_macro(a_macro, call, @scope, @path_lookup, @a_def)[0]
      elsif node = @node
        check_repeatable(node)
        @program.expand_macro(node, @scope, @path_lookup, @free_vars, @a_def)[0]
      else
        raise Error.new("BUG: a macro rerun with neither a macro nor a node")
      end
    end

    # A macro can change a constant without writing any text. Check the
    # whole expression, including selection blocks, before executing it.
    private def check_repeatable(node : ASTNode) : Nil
      unless repeatable?(node)
        raise Refusal.new("cannot prove a method-list macro is safe to repeat")
      end
    end

    private def repeatable?(node : ASTNode, bound_name : String? = nil) : Bool
      case node
      when MacroLiteral, Nop, StringLiteral, SymbolLiteral, NumberLiteral, BoolLiteral, NilLiteral
        true
      when Var
        # An unbound variable can invoke a top-level macro operation.
        node.name == bound_name
      when Expressions
        node.expressions.all? { |expression| repeatable?(expression, bound_name) }
      when MacroExpression
        repeatable?(node.exp, bound_name)
      when Call
        receiver = node.obj || return false
        return false if node.named_args || node.block_arg
        if receiver.is_a?(Path)
          return false unless node.name.in?("methods", "all_methods", "has_method?")
        else
          return false unless node.name.in?("size", "empty?", "first", "last", "name", "stringify", "id", "select", "starts_with?", "ends_with?")
          return false unless repeatable?(receiver, bound_name)
        end
        if block = node.block
          return false unless node.name == "select" && block.args.size == 1_u8
          return false if block.unpacks || block.splat_index
          return false unless repeatable?(block.body, block.args.first.name)
        end
        node.args.all? { |argument| repeatable?(argument, bound_name) }
      else
        false
      end
    end
  end

  # The macro expansions running now, innermost last, each with its
  # `MethodListExpansion` once it reads a list of methods.
  class MethodListFrames
    record Frame, site : Location?, after_top_level : Bool, rerun : MacroRerun

    @list_of_frames = [] of Frame
    @list_of_expansions = [] of MethodListExpansion?

    def push(site : Location?, after_top_level : Bool, rerun : MacroRerun) : Nil
      @list_of_frames << Frame.new(site, after_top_level, rerun)
      @list_of_expansions << nil
    end

    # Ends the innermost expansion; returns its `MethodListExpansion`, if it
    # read a list of methods.
    def pop(output : String?) : MethodListExpansion?
      @list_of_frames.pop?
      expansion = @list_of_expansions.pop?
      if expansion
        expansion.output = output
        @last_finished = expansion
      end
      expansion
    end

    @last_finished : MethodListExpansion?

    # Gives *virtual_file* to the expansion that just produced *source*, when
    # it read a list of methods.
    def attach(source : String, virtual_file : VirtualFile) : Nil
      expansion = @last_finished || return
      @last_finished = nil
      expansion.virtual_file = virtual_file if expansion.output.same?(source) || expansion.output == source
    end

    # The `MethodListExpansion` of the innermost expansion, made on its first
    # read; `nil` outside any expansion.
    def current : MethodListExpansion?
      frame = @list_of_frames.last? || return nil
      @list_of_expansions[-1] ||= MethodListExpansion.new(frame.site, frame.after_top_level, frame.rerun)
    end
  end

  # Answers the method-list reads of one expansion run again: each read gets
  # what the original build answered, with the methods a build server adds
  # or removes in or out of the lists that contain them.
  class MethodListReplay
    @next_read_index = 0_u32

    def initialize(@list_of_reads : Array(MethodListRead), @list_of_added : Array(Def), @list_of_removed : Array(Def))
    end

    def methods(type : Type, kind : String) : Array(Def)
      edited(next_read(type, kind)).list_of_defs
    end

    # Whether the replay consumed exactly the original observations.
    def complete? : Bool
      @next_read_index == @list_of_reads.size
    end

    # Match the visible declarations of each edited owner to the actual
    # source that FileEdit parsed. An emitted copy can carry the location
    # of its original, even in another class nested in this same file.
    def check_origins(list_of_edits : Array(FileEdit)) : Nil
      @list_of_reads.each do |read|
        next if read.kind == "has_method?"
        @list_of_added.each do |added|
          check_origin(added, list_of_edits) if MethodListReplay.lists?(read.type, read.kind, added.owner)
        end
        read.list_of_defs.each do |a_def|
          next if @list_of_removed.any?(&.same?(a_def))
          next unless @list_of_added.any? { |added| added.owner.same?(a_def.owner) } ||
                      @list_of_removed.any? { |removed| removed.owner.same?(a_def.owner) && read.list_of_defs.any?(&.same?(removed)) }
          check_origin(a_def, list_of_edits)
        end
      end
    end

    private def check_origin(a_def : Def, list_of_edits : Array(FileEdit)) : Nil
      owner = a_def.owner
      openings = owner.instance_type.locations
      refuse_order(owner) unless openings && openings.size == 1_u8
      site = a_def.location || refuse_order(owner)
      direct = FileEdit::DirectDeclaration.new(openings.first, site, a_def.name, owner.metaclass?)
      refuse_order(owner) unless list_of_edits.any? { |edit| edit.direct_declarations.includes?(direct) }
    end

    # *read* as the original build would have made it with the edit.
    def edited(read : MethodListRead) : MethodListRead
      if read.kind == "has_method?"
        name = read.name
        added = @list_of_added.any? { |added_def| added_def.name == name && MethodListReplay.lists?(read.type, "all_methods", added_def.owner) }
        return added ? MethodListRead.new(read.type, read.kind, read.list_of_defs, name, true) : read
      end
      list_of_visible_removals = [] of Def
      list_of_defs = read.list_of_defs.reject do |a_def|
        removed = @list_of_removed.any?(&.same?(a_def))
        list_of_visible_removals << a_def if removed
        removed
      end
      # ModuleType#add_def inserts an overload before the first one it
      # outranks. Two incomparable overloads can trade places when a third
      # disappears. A single survivor has only one possible position in
      # its group. Check this even when the edit also adds a new name.
      # RestrictionsAugmenter or an alias declared below the class can
      # change comparison inputs after the initial declaration pass.
      # Comparing those inputs now cannot justify a changed overload group.
      list_of_visible_removals.each do |removed|
        if list_of_defs.count { |a_def| a_def.name == removed.name && a_def.owner.same?(removed.owner) } > 1_u8
          refuse_order(removed.owner)
        end
      end
      list_of_added = @list_of_added.select { |a_def| MethodListReplay.lists?(read.type, read.kind, a_def.owner) }
      if list_of_added.empty?
        # all_methods lists each owner in turn. Removing a method can
        # change the order within that owner, independently of its parents.
        list_of_visible_removals.map(&.owner).uniq!.each do |owner|
          survivors = list_of_defs.select { |a_def| a_def.owner.same?(owner) }
          check_order(owner, survivors, list_of_added)
        end
      else
        # Insertion needs one owner to establish the new group's position.
        check_order(read.type, list_of_defs, list_of_added)
      end
      MethodListRead.new(read.type, read.kind, list_of_defs, read.name, read.answer)
    end

    # Rebuild the visible table in private storage, in the declaration
    # order of ModuleType#add_def. Keep the original objects for comparison:
    # two definitions called a can have different arguments and bodies.
    private def check_order(type : Type, list_of_defs : Array(Def), list_of_added : Array(Def)) : Nil
      return if list_of_defs.empty? && list_of_added.empty?
      owner = type.as?(ModuleType) || refuse_order(type)
      locations = owner.instance_type.locations
      opening = locations.first if locations && locations.size == 1_u8
      refuse_order(type) unless opening && opening.filename.is_a?(String)
      refuse_order(type) unless opening.line_number.positive? && opening.column_number.positive?

      list_of_sites = Set(Location).new
      list_of_declarations = (list_of_defs + list_of_added).map do |a_def|
        site = declaration_site(a_def, owner, opening)
        refuse_order(owner) unless list_of_sites.add?(site)
        {site, a_def}
      end
      list_of_declarations.sort_by!(&.first)
      groups_by_name = {} of String => Array(DefWithMetadata)
      list_of_declarations.each do |(_, a_def)|
        group = groups_by_name[a_def.name] ||= [] of DefWithMetadata
        candidate = DefWithMetadata.new(a_def)
        insertion, replaces = candidate.insertion_point(group, owner)
        # A replacement would require relinking previous_def in the program.
        refuse_order(owner) if replaces
        group.insert(insertion, candidate)
      end

      # A new name can enter at a group boundary. All retained definitions
      # must already occur in the exact order the new table would produce.
      position = 0_u32
      groups_by_name.each_value do |group|
        group.each do |entry|
          if list_of_added.any?(&.same?(entry.def))
            # Only a new name is independent of RestrictionsAugmenter and
            # aliases that became known after the first declaration pass.
            refuse_order(owner) unless group.size == 1_u8
            list_of_defs.insert(position, entry.def)
          else
            refuse_order(owner) unless list_of_defs[position]?.try(&.same?(entry.def))
          end
          position += 1_u32
        end
      end
      refuse_order(owner) unless position == list_of_defs.size
    end

    private def declaration_site(a_def : Def, type : ModuleType, opening : Location) : Location
      location = a_def.location
      refuse_order(type) unless location && a_def.owner.same?(type) && !a_def.previous
      # The compiler appends a default initializer after user definitions,
      # but gives it the owner's location. Only a later site in the same
      # physical file can stand for a declaration in source order.
      position = location <=> opening
      refuse_order(type) unless position && position.positive? && location.column_number.positive?
      location
    end

    private def refuse_order(type : Type) : NoReturn
      raise Refusal.new("cannot prove the declaration order of methods for #{type}")
    end

    def has_method?(type : Type, name : String) : Bool
      read = next_read(type, "has_method?")
      raise Refusal.new("a macro asked #{type}.has_method?(#{name}) again with another name") unless read.name == name
      return true if @list_of_added.any? { |added_def| added_def.name == name && MethodListReplay.lists?(type, "all_methods", added_def.owner) }
      if read.answer && @list_of_removed.any? { |removed_def| removed_def.name == name && MethodListReplay.lists?(type, "all_methods", removed_def.owner) }
        raise Refusal.new("a macro asked #{type}.has_method?(#{name}) of a removed method")
      end
      read.answer
    end

    # Whether the methods of *owner* are in a list of *kind* for *type*.
    def self.lists?(type : Type, kind : String, owner : Type) : Bool
      return true if same_table?(type, owner)
      kind != "methods" && type.ancestors.any? { |ancestor| same_table?(ancestor, owner) }
    end

    # An instantiated generic delegates its declarations to its generic
    # type. This identity still holds after removal of the last method.
    private def self.same_table?(type : Type, owner : Type) : Bool
      return true if type.same?(owner)
      table = type.defs || return false
      table.same?(owner.defs)
    end

    private def next_read(type : Type, kind : String) : MethodListRead
      read = @list_of_reads[@next_read_index]? || raise Refusal.new("a macro run again read more lists of methods than before")
      @next_read_index += 1_u32
      unless read.type.same?(type) && read.kind == kind
        raise Refusal.new("a macro run again read the methods of #{type}, it read those of #{read.type} before")
      end
      read
    end
  end
end
