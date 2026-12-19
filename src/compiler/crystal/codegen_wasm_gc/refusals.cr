# crystal: strict

module Crystal::WasmGC
  # Reports unsupported constructs at the source token while the normalized
  # tree still contains the original syntax. Collect declarations first so a
  # forward reference to a user library or class gets the same diagnostic.
  class Refusals < Visitor
    class Declarations < Visitor
      getter list_of_libraries = [] of Array(String)
      getter list_of_classes = [] of Array(String)
      getter aliases = {} of Array(String) => ASTNode

      # Records declaration paths independently of source order.
      def visit(node : ASTNode) : Bool
        case node
        when LibDef
          @list_of_libraries << node.name.names
          return false
        when ClassDef
          @list_of_classes << node.name.names unless node.struct?
        when Alias
          @aliases[node.name.names] = node.value
        when Def, Macro
          return false
        end
        true
      end
    end

    # Checks a single normalized compilation unit before prelude expansion.
    def self.check(node : ASTNode) : Nil
      declarations = Declarations.new
      node.accept(declarations)
      node.accept(new(declarations))
    end

    private def initialize(@declarations : Declarations)
    end

    # Preserves ordinary calls and declarations for semantic analysis.
    def visit(node : ASTNode) : Bool
      case node
      when PointerOf
        node.raise "wasm32-gc does not support pointerof"
      when Generic
        constructor = node.name
        if constructor.is_a?(Path) && constructor.single?("Pointer") && node.type_vars.size == 1
          element = node.type_vars.first
          if managed?(element, @declarations.aliases.size.to_u32)
            node.raise "wasm32-gc does not support Pointer(#{element}) to a managed object"
          end
        end
      when Call
        receiver = node.obj
        if receiver.is_a?(Path)
          if receiver.single?("Fiber")
            node.raise "wasm32-gc does not support fibers (Fiber.#{node.name})"
          end
          if @declarations.list_of_libraries.includes?(receiver.names) ||
             (receiver.single?("LibC") && !@declarations.list_of_classes.includes?(receiver.names))
            node.raise "wasm32-gc does not support lib calls (#{receiver}.#{node.name})"
          end
        elsif !receiver && node.name == "spawn"
          node.raise "wasm32-gc does not support fibers (spawn)"
        end
      when LibDef, Macro
        # The call site, rather than its C declaration, is the useful location.
        return false
      end
      true
    end

    # A bounded alias walk leaves cyclic or unresolved names to the frontend.
    private def managed?(element : ASTNode, remaining : UInt32) : Bool
      case element
      when Path
        if remaining > 0 && (target = @declarations.aliases[element.names]?)
          return managed?(target, remaining - 1_u32)
        end
        return true if @declarations.list_of_classes.includes?(element.names)
        return false unless element.names.size == 1
        case element.names.first
        when "Object", "Reference", "String", "Array", "Hash", "Buffer", "Proc",
             "Exception", "IndexError", "OverflowError", "KeyError"
          true
        else
          false
        end
      when Generic
        constructor = element.name
        if constructor.is_a?(Path) && constructor.single?("Union")
          return element.type_vars.any? { |member| managed?(member, remaining) }
        end
        managed?(constructor, remaining)
      when ProcNotation
        true
      else
        false
      end
    end
  end
end
