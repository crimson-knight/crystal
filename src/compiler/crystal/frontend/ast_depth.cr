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
        end
      end
    end

    # Checks *root* without recursing through its full depth. Uses *filename*
    # when the first node beyond the limit has no source location.
    def self.check(root : ASTNode, filename : String | VirtualFile) : Nil
      Walker.new(filename).check(root)
    end
  end
end
