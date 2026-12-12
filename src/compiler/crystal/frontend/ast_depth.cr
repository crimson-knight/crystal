module Crystal
  # Iterative post-parse AST nesting depth check for the browser/WASI frontend.
  #
  # The parser's call-depth guard (`Parser::MAX_PARSE_RECURSION`) bounds
  # recursion during parsing, whereas constructs that parse iteratively into a
  # deep left-nested AST (`a && b && c...`, `a.b.c...`, `a[0][0]...`,
  # `a rescue b...`, `Int32****...`) would otherwise trap the ~1 MB browser VM
  # call stack later in normalize or semantic visitors.
  module FrontendAstDepth
    MAX_AST_DEPTH = 128

    private class ChildCollector < Visitor
      getter list_of_children = [] of ASTNode

      def visit(node : ASTNode) : Bool
        @list_of_children << node
        false
      end
    end

    # Walks *root* with an explicit heap stack and raises `SyntaxException`
    # when any node exceeds `MAX_AST_DEPTH`.
    def self.check(root : ASTNode, filename : String | VirtualFile) : Nil
      stack = [{root, 1}]
      until stack.empty?
        node, depth = stack.pop
        if depth > MAX_AST_DEPTH
          location = node.location
          line_number = location ? location.line_number : 1
          column_number = location ? location.column_number : 1
          location_file = location ? location.filename : nil
          resolved_filename = if location_file.is_a?(String) || location_file.is_a?(VirtualFile)
                                location_file
                              else
                                filename
                              end
          raise SyntaxException.new(
            "syntax nesting too deep (exceeds #{MAX_AST_DEPTH})",
            line_number,
            column_number,
            resolved_filename,
          )
        end
        collector = ChildCollector.new
        node.accept_children(collector)
        collector.list_of_children.each { |child| stack.push({child, depth + 1}) }
      end
    end
  end
end
