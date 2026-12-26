module Crystal
  class Program
    BOUNDS_PLACEMENT_ERROR = "@[Bounds] applies to methods. Name the parameters on the method annotation"

    # The last name of every alias the program declares.
    getter names_of_aliases = Set(String).new

    # Refuses *ann*, which no method takes, when it names `@[Bounds]` from
    # *scope*. Does nothing for any other annotation. Looking an alias up
    # resolves it, so call this once the aliases are resolved in the order the
    # program declares them.
    def refuse_misplaced_bounds(ann : Annotation, scope : Type) : Nil
      name = ann.path.names.last
      return unless name.in?("Bounds", "MethodBounds") || names_of_aliases.includes?(name)
      ann.raise BOUNDS_PLACEMENT_ERROR if names_bounds_annotation?(ann.path, scope) || annotation_at?(ann.path, scope) == bounds_annotation
    end

    # Whether *path* is the bare name `Bounds`, or `::Bounds`, and *scope* sees
    # no annotation of the program's own by that name. A type of that name that
    # is no annotation, such as a struct, does not count: `@[Bounds]` could not
    # mean it.
    def names_bounds_annotation?(path : Path, scope : Type) : Bool
      return false unless path.single?("Bounds")
      found = annotation_at?(path, scope)
      found.nil? || found == bounds_annotation
    end

    # The annotation *path* names when looked up from *scope*. A name that does
    # not exist there, or that *scope* may not use, gives nil: the pass that
    # needs the annotation reports it. An alias that names nothing raises its
    # own error here, since the alias is not resolved a second time.
    private def annotation_at?(path : Path, scope : Type) : AnnotationType?
      scope.lookup_type?(path, allow_typeof: false).as?(AnnotationType)
    end
  end
end
