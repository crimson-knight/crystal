# crystal: strict

# :nodoc:
# Checks normalized source for operations the managed target cannot lower.
module Crystal::WasmGC
  # Reports unsupported operations at the original source token before
  # semantic analysis expands the prelude.
  class Refusals < Visitor
    # :nodoc:
    # Collects declaration paths before checking uses, including forward references.
    class Declarations < Visitor
      # Returns the set of library paths, each split into namespace components.
      getter set_of_libraries = Set(Array(String)).new
      # Returns the set of class paths, each split into namespace components.
      getter set_of_classes = Set(Array(String)).new
      # Returns alias targets keyed by their namespace components.
      getter aliases = {} of Array(String) => ASTNode

      # Records declaration paths and returns whether to visit the children.
      def visit(node : ASTNode) : Bool
        case node
        when LibDef
          @set_of_libraries << node.name.names
          return false
        when ClassDef
          @set_of_classes << node.name.names unless node.struct?
        when Alias
          @aliases[node.name.names] = node.value
        when Def, Macro
          return false
        end
        true
      end
    end

    # Checks a normalized compilation unit. Raises `TypeException` at the
    # first unsupported operation.
    def self.check(node : ASTNode) : Nil
      declarations = Declarations.new
      node.accept(declarations)
      node.accept(new(declarations))
    end

    private def initialize(@declarations : Declarations)
    end

    # Returns whether to visit the children of *node*. Raises `TypeException`
    # at unsupported calls, pointer types and address expressions.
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
          if @declarations.set_of_libraries.includes?(receiver.names) ||
             (receiver.single?("LibC") && !@declarations.set_of_classes.includes?(receiver.names))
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
        return true if @declarations.set_of_classes.includes?(element.names)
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
