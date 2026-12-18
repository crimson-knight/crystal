module Crystal
  # Post-parse AST nesting depth check for the browser/WASI frontend.
  #
  # The parser's call-depth guard (`Parser::MAX_PARSE_RECURSION`) bounds
  # recursion during parsing, whereas constructs that parse iteratively into a
  # deep left-nested AST (`a && b && c...`, `a.b.c...`, `a[0][0]...`,
  # `a rescue b...`, `Int32****...`) would otherwise trap the ~1 MB browser VM
  # call stack later in normalize or semantic visitors.
  module FrontendAstDepth
    MAX_AST_DEPTH = 128_u8

    private class DepthVisitor < Visitor
      @depth : UInt8 = 0_u8

      def initialize(@filename : String | VirtualFile)
      end

      def visit(node : ASTNode) : Bool
        @depth += 1_u8
        if @depth > MAX_AST_DEPTH
          location = node.location
          line_number = location ? location.line_number : 1
          column_number = location ? location.column_number : 1
          location_file = location ? location.filename : nil
          resolved_filename = if location_file.is_a?(String) || location_file.is_a?(VirtualFile)
                                location_file
                              else
                                @filename
                              end
          raise SyntaxException.new(
            "syntax nesting too deep (exceeds #{MAX_AST_DEPTH})",
            line_number,
            column_number,
            resolved_filename,
          )
        end
        true
      end

      def end_visit(node : ASTNode) : Nil
        @depth -= 1_u8
      end
    end

    # Walks *root* with a bounded depth counter (zero per-node allocation) and
    # raises `SyntaxException` when any node exceeds `MAX_AST_DEPTH`.
    def self.check(root : ASTNode, filename : String | VirtualFile) : Nil
      root.accept(DepthVisitor.new(filename))
    end
  end
end
