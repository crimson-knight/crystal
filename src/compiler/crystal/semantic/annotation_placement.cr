module Crystal
  # Code the top-level pass passes by without reading inside: a method or
  # fun with its parameters and body, a constant's value, or a `typeof`.
  # *scope* is the type the names written inside are looked up from.
  record UnreadBody, node : ASTNode, scope : Type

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
  class CheckAnnotationsInsideBodies < Visitor
    COMPUTED_NAME_ERROR = "an annotation in macro text inside a method, fun, constant or typeof must have its name written out, because the text is checked without expanding it. Write the annotation's name in place of the macro expression"
    PUT_BY_A_CALL       = "and this call puts it inside a method, fun, constant or typeof"

    @scope : Type
    @list_of_macros : Set(Macro)
    @names_of_macros : Set(String)

    # *list_of_macros* holds every macro whose text starts an annotation,
    # and *names_of_aliases* the last name of every alias: an annotation
    # start can name `@[Bounds]` only as `Bounds`, through an alias, or by
    # a name a macro expression builds.
    def initialize(@program : Program, @list_of_bodies : Array(UnreadBody), list_of_macros : Array(Macro), names_of_aliases : Set(String))
      @scope = @program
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
      return true unless node.has_any_args? || node.block || @names_of_macros.includes?(node.name)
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
        node.lookup_macro(node.global? ? @program : @scope.metaclass)
      end
    end

    private def raise_at(location : Location, message : String) : NoReturn
      Nop.new.at(location).raise message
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
