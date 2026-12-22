module Crystal
  # Code the top-level pass passes by without reading inside: a method or
  # fun with its parameters and body, a constant's value, or a `typeof`.
  # *scope* is the type the names written inside are looked up from, and
  # *receiver* the type a call without a receiver goes to: the type itself
  # for an instance method, its metaclass for a class method and for code
  # in the type's own body.
  record UnreadBody, node : ASTNode, scope : Type, receiver : Type

  class Program
    BOUNDS_PLACEMENT_ERROR = "@[Bounds] applies to methods. Name the parameters on the method annotation"

    # The annotation type *ann* names, looked up from *scope*. An unknown
    # name, or a name that is not an annotation, is an error wherever the
    # annotation is written.
    def lookup_annotation(ann : Annotation, scope : Type) : AnnotationType
      # `Int::Primitive` and `File::Flags` exist beside the top-level
      # annotations of those names, and an annotation cannot yet be written
      # `::Primitive`, so the bare names mean the annotations.
      if ann.path.single?("Primitive")
        type = primitive_annotation
      elsif ann.path.single?("Flags")
        type = flags_annotation
      else
        type = scope.lookup_type(ann.path, allow_typeof: false)
      end

      unless type.is_a?(AnnotationType)
        ann.raise "#{ann.path} is not an annotation, it's a #{type.type_desc}"
      end

      type
    end

    # Looks up an annotation no declaration takes: its name must exist, and
    # `@[Bounds]`, which applies to a method, is refused.
    def check_annotation_without_declaration(ann : Annotation, scope : Type) : Nil
      return unless lookup_annotation(ann, scope) == bounds_annotation
      ann.raise BOUNDS_PLACEMENT_ERROR
    end

    # Whether *path*, read from text that is not code yet, names `@[Bounds]`
    # when looked up from *scope*. A name that does not exist there names
    # nothing.
    def names_bounds_annotation?(path : Path, scope : Type) : Bool
      scope.lookup_type?(path, allow_typeof: false) == bounds_annotation
    end

    # The macros whose text starts an annotation, and the last name of
    # every alias, as the top-level pass declares them: what
    # `CheckAnnotationsInsideBodies` needs to know which macro calls can put
    # `@[Bounds]`, or an annotation whose name cannot be read, inside a body.
    getter list_of_macros_holding_annotations = [] of Macro
    getter names_of_aliases = Set(String).new

    # Checks the annotations inside *list_of_bodies*, the code a top-level
    # pass did not read inside, once every declaration it made is known.
    # Raises `Crystal::TypeException` for the first annotation that cannot
    # stand there.
    def check_annotations_inside(list_of_bodies : Array(UnreadBody)) : Nil
      CheckAnnotationsInsideBodies.new(self, list_of_bodies, list_of_macros_holding_annotations, names_of_aliases).perform
    end
  end

  # Checks the annotations written where the top-level pass does not read:
  # inside the methods, funs, constant values and `typeof`s it passed by. It
  # runs once every declaration is known, so each name is looked up as the
  # compiler looks up any type name.
  #
  # Inside those places an annotation has no declaration to apply to, so its
  # name must exist and `@[Bounds]` is refused. Macro text there is not code
  # until it expands, and a method that nothing calls never expands it, so
  # the text is read as written: an annotation start that names `@[Bounds]`
  # is refused, and one whose name a macro expression builds is refused
  # because it cannot be read. The text of a macro the body calls by name
  # counts as the body's text, under both rules.
  #
  # A call without a receiver can reach a macro in one type and a method of
  # the same name in another: in a subclass, in a type that includes the
  # module, or in a block that runs `with` another object. Such a call is
  # refused here only when it reaches the same macro everywhere it can run.
  # Otherwise the main pass, which knows the type, checks what it expands.
  class CheckAnnotationsInsideBodies < Visitor
    COMPUTED_NAME_ERROR = "an annotation in macro text inside a method, fun, constant or typeof must have its name written out, because the text is checked without expanding it. Write the annotation's name in place of the macro expression"
    PUT_BY_A_CALL       = "and this call puts it inside a method, fun, constant or typeof"

    @scope : Type
    @receiver : Type
    # The methods whose blocks hold the node being read, outermost first.
    @names_of_block_calls = [] of String
    # Whether the body being read holds an annotation, or macro text that
    # starts one.
    @holds_an_annotation = false
    # Every type the program declares, read once a call needs it.
    @list_of_declared_types : Array(Type)?
    @list_of_macros : Set(Macro)
    @names_of_macros : Set(String)

    # *list_of_macros* holds every macro whose text starts an annotation,
    # and *names_of_aliases* the last name of every alias: an annotation
    # start can name `@[Bounds]` only as `Bounds`, through an alias, or by
    # a name a macro expression builds.
    def initialize(@program : Program, @list_of_bodies : Array(UnreadBody), list_of_macros : Array(Macro), names_of_aliases : Set(String))
      @scope = @program
      @receiver = @program
      @list_of_macros = Set(Macro).new.compare_by_identity
      list_of_macros.each do |a_macro|
        @list_of_macros << a_macro if can_name_bounds?(a_macro, names_of_aliases)
      end
      @names_of_macros = @list_of_macros.map(&.name).to_set
    end

    # Reads every body in turn. Raises `Crystal::TypeException` for the first
    # annotation that cannot stand there.
    def perform : Nil
      reads_every_body = !@list_of_macros.empty?
      @list_of_bodies.each do |body|
        node = body.node
        next if node.is_a?(Def) && !node.holds_an_annotation? && !reads_every_body

        @scope = body.scope
        @receiver = body.receiver
        @holds_an_annotation = node.is_a?(Def) ? node.holds_an_annotation? : AnnotationFinder.new.found_in?(node)
        node.accept self
      end
    end

    def visit(node : Annotation) : Bool
      @program.check_annotation_without_declaration(node, @scope)
      true
    end

    def visit(node : Arg) : Bool
      node.parsed_annotations.try &.each do |ann|
        @program.check_annotation_without_declaration(ann, @scope)
      end
      true
    end

    def visit(node : MacroLiteral) : Bool
      node.list_of_annotation_heads.try &.each do |head|
        path = head.path
        if path.nil?
          raise_at(head.location, COMPUTED_NAME_ERROR)
        elsif @program.names_bounds_annotation?(path, @scope)
          raise_at(head.location, Program::BOUNDS_PLACEMENT_ERROR)
        end
      end
      false
    end

    # What a macro expression computes exists only when it expands; the
    # main pass checks it there.
    def visit(node : MacroExpression | MacroVar) : Bool
      false
    end

    # Only the text of a macro block is body text; its condition is macro
    # code.
    def visit(node : MacroIf) : Bool
      node.then.accept self
      node.else.accept self
      false
    end

    def visit(node : MacroFor) : Bool
      node.body.accept self
      false
    end

    # Walks ordinary calls as written. A macro receives syntax as data.
    # Check its own text here and let the main pass check any argument
    # or default that the macro pastes into the expansion.
    def visit(node : Call) : Bool
      reads_inside = check_call(node)
      @names_of_block_calls << node.name if node.block
      reads_inside
    end

    def end_visit(node : Call) : Nil
      @names_of_block_calls.pop if node.block
    end

    # Checks *node* when it calls a macro. Returns whether what is written
    # inside it is code.
    #
    # Looking a receiver up resolves the alias it names and creates the types
    # that alias writes, ahead of the order a program without annotations
    # has. So this looks up only the calls that can matter: one that shares a
    # listed macro's name, and one whose arguments may hold an annotation.
    private def check_call(node : Call) : Bool
      unless @names_of_macros.includes?(node.name)
        return true unless @holds_an_annotation && (node.has_any_args? || node.block)
      end
      a_macro = macro_called_by(node) || return true
      check_macro_call(node, a_macro)
      false
    end

    def visit(node : ASTNode) : Bool
      true
    end

    # Refuses a call to a macro whose text writes `@[Bounds]`, or an
    # annotation whose name a macro expression builds: the call puts that
    # text inside this body.
    private def check_macro_call(node : Call, a_macro : Macro) : Nil
      return unless @list_of_macros.includes?(a_macro)
      return unless node.obj || reaches_everywhere?(node, a_macro)

      HeadFinder.new.heads_of(a_macro).each do |head|
        path = head.path
        if path.nil?
          node.raise "#{COMPUTED_NAME_ERROR}. Macro '#{a_macro.name}' builds an annotation's name at #{head.location}, #{PUT_BY_A_CALL}"
        elsif @program.names_bounds_annotation?(path, @scope)
          node.raise "#{Program::BOUNDS_PLACEMENT_ERROR}. Macro '#{a_macro.name}' writes @[Bounds] at #{head.location}, #{PUT_BY_A_CALL}"
        end
      end
    end

    # Whether the text of *a_macro* starts an annotation that can be
    # `@[Bounds]`: by that name, by an alias's, or by one it computes.
    private def can_name_bounds?(a_macro : Macro, names_of_aliases : Set(String)) : Bool
      HeadFinder.new.heads_of(a_macro).any? do |head|
        path = head.path
        next true if path.nil?

        name = path.names.last
        name == "Bounds" || names_of_aliases.includes?(name)
      end
    end

    # The macro *node* calls, found as the compiler finds it when it types
    # the call.
    private def macro_called_by(node : Call) : Macro?
      receiver = node.obj
      if receiver.is_a?(Path)
        receiver_type = @scope.lookup_type?(receiver)
        return nil unless receiver_type

        found = receiver_type.remove_alias.metaclass.lookup_macro(node.name, node.args, node.named_args)
        found.is_a?(Macro) ? found : nil
      elsif receiver.nil?
        node.lookup_macro(node.global? ? @program : @receiver)
      end
    end

    # Whether *node*, a call without a receiver, reaches *a_macro* from every
    # type its body can run in, and no type a block could run it `with` has
    # a method or another macro of that name.
    private def reaches_everywhere?(node : Call, a_macro : Macro) : Bool
      return true if node.global?
      in_with_block = @names_of_block_calls.any? { |name| yields_with_an_object?(name) }
      declared_types.each do |type|
        {type, type.metaclass}.each do |receiver|
          return false if runs_in?(receiver) && !node.lookup_macro(receiver).same?(a_macro)
          return false if in_with_block && answers_otherwise?(receiver, node, a_macro)
        end
      end
      true
    end

    # Whether *type* itself has a method or another macro that *node* names.
    private def answers_otherwise?(type : Type, node : Call, a_macro : Macro) : Bool
      found = type.lookup_macro(node.name, node.args, node.named_args)
      return false if found.nil?
      !(found.is_a?(Macro) && found.same?(a_macro))
    end

    # Whether a method called *name* runs its block `with` another object.
    private def yields_with_an_object?(name : String) : Bool
      @list_of_bodies.any? do |body|
        node = body.node
        node.is_a?(Def) && node.name == name && WithYieldFinder.new.found_in?(node)
      end
    end

    # Whether the body, written for calls to `@receiver`, also runs for calls
    # to *type*: a subclass of it, or a type that includes or extends it.
    private def runs_in?(type : Type) : Bool
      if @receiver.metaclass?
        return false if !type.metaclass? || @receiver.instance_type.module?
        inherits?(type.instance_type, @receiver.instance_type)
      else
        inherits?(type, @receiver)
      end
    end

    private def inherits?(type : Type, ancestor : Type) : Bool
      type.ancestors.any? do |found|
        found == ancestor || (found.is_a?(GenericInstanceType) && found.generic_type == ancestor)
      end
    end

    private def declared_types : Array(Type)
      @list_of_declared_types ||= begin
        list_of_types = [] of Type
        add_types_in(@program, list_of_types)
        @program.file_modules.each_value { |file_module| add_types_in(file_module, list_of_types) }
        list_of_types
      end
    end

    # An alias names a type that is already in the list.
    private def add_types_in(namespace : Type, list_of_types : Array(Type)) : Nil
      namespace.types?.try &.each_value do |type|
        next if type.is_a?(AliasType)
        list_of_types << type
        add_types_in(type, list_of_types)
      end
    end

    private def raise_at(location : Location, message : String) : NoReturn
      Nop.new.at(location).raise message
    end

    # Looks for an annotation, or macro text that starts one.
    private class AnnotationFinder < Visitor
      @is_found = false

      def found_in?(node : ASTNode) : Bool
        node.accept self
        @is_found
      end

      def visit(node : Annotation) : Bool
        @is_found = true
        false
      end

      def visit(node : Arg) : Bool
        @is_found = true if node.parsed_annotations
        !@is_found
      end

      def visit(node : MacroLiteral) : Bool
        @is_found = true if node.list_of_annotation_heads
        false
      end

      def visit(node : ASTNode) : Bool
        !@is_found
      end
    end

    # Looks for `with object yield` in a method's body. Macro text that
    # mentions `yield` counts, because it can expand to one.
    private class WithYieldFinder < Visitor
      @is_found = false

      def found_in?(a_def : Def) : Bool
        a_def.body.accept self
        @is_found
      end

      def visit(node : Yield) : Bool
        @is_found = true if node.scope
        !@is_found
      end

      def visit(node : MacroLiteral) : Bool
        @is_found = true if node.value.includes?("yield")
        false
      end

      def visit(node : ASTNode) : Bool
        !@is_found
      end
    end

    # Collects the annotation starts in a macro's text.
    private class HeadFinder < Visitor
      @list_of_heads = [] of MacroAnnotationHead

      def heads_of(a_macro : Macro) : Array(MacroAnnotationHead)
        a_macro.body.accept self
        @list_of_heads
      end

      def visit(node : MacroLiteral) : Bool
        node.list_of_annotation_heads.try { |list_of_heads| @list_of_heads.concat(list_of_heads) }
        false
      end

      def visit(node : ASTNode) : Bool
        true
      end
    end
  end
end
