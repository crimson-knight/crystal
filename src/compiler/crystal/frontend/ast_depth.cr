# crystal: strict

module Crystal
  # Bounds syntax before normalization, including the long left-hand spines
  # the parser builds iteratively for chains of operators and method calls.
  module FrontendAstDepth
    MAX_AST_DEPTH = 128_u8

    # Collect just one level of children per call. Reuse the same visitor and
    # pending stack throughout the walk, even for a very wide source file.
    private class Walker < Visitor
      @list_of_pending = [] of {ASTNode, UInt8}
      @child_depth = 1_u8

      def initialize(@filename : String | VirtualFile)
      end

      # Adds each child to the stack and keeps accept from recursing into it.
      def visit(node : ASTNode) : Bool
        @list_of_pending << {node, @child_depth}
        false
      end

      # The root counts as one. The largest recorded depth is the first
      # refused value, 129, because only accepted nodes expose their children.
      def check(root : ASTNode) : Nil
        @list_of_pending << {root, 1_u8}
        while pending_node = @list_of_pending.pop?
          node, depth = pending_node
          if depth > MAX_AST_DEPTH
            location = node.location
            raise SyntaxException.new(
              "syntax nesting too deep (exceeds #{MAX_AST_DEPTH})",
              location ? location.line_number : 1,
              location ? location.column_number : 1,
              location ? (location.filename || @filename) : @filename,
            )
          end
          @child_depth = depth + 1_u8
          node.accept_children(self)
          # The generic visitor skips annotation arguments on parameters
          # and treats declaration names as bindings. Both count as syntax.
          case node
          when Arg
            node.parsed_annotations.try &.each &.accept self
          when ClassDef, ModuleDef, AnnotationDef, LibDef, EnumDef, Alias
            node.name.accept self
          end
        end
      end
    end

    # Check bytes before constructing a lexer. Every frontend file and
    # expansion has its own root, checked before normalization or cloning.
    # The native compiler enables this explicitly for an embedded check.
    def self.parse(source : String, filename : String | VirtualFile, *, enforces_limits : Bool, &parse_root : -> ASTNode) : ASTNode
      if enforces_limits && !source.valid_encoding?
        raise SyntaxException.new("malformed UTF-8 source", 1, 1, filename)
      end
      root = parse_root.call
      check(root, filename) if enforces_limits
      root
    end

    # Checks *root* without recursing through its full depth. Uses *filename*
    # when the first node beyond the limit has no source location.
    def self.check(root : ASTNode, filename : String | VirtualFile) : Nil
      Walker.new(filename).check(root)
    end
  end
end
