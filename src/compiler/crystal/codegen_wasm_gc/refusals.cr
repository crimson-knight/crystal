# crystal: strict

# Checks normalized source for operations the managed target cannot lower.
module Crystal::WasmGC
  # Reports unsupported operations at the original source token before
  # semantic analysis expands the prelude.
  class Refusals < Visitor
    # Collects declaration paths before checking uses, including forward references.
    # The second pass uses these paths to distinguish application names
    # from entry points that need a native runtime.
    class Declarations < Visitor
      # Returns the set of library paths, each split into namespace components.
      getter set_of_libraries = Set(Array(String)).new
      # Returns the set of class paths, each split into namespace components.
      getter set_of_classes = Set(Array(String)).new
      # Returns the paths of all classes, structs and modules.
      getter set_of_types = Set(Array(String)).new
      # Returns the names of all methods and macros, whatever their scope.
      getter set_of_methods = Set(String).new
      # Returns the number of required files, including the prelude that the
      # compiler adds.
      getter count_of_requires = 0_u32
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
          @set_of_types << node.name.names
        when ModuleDef
          @set_of_types << node.name.names
        when Require
          @count_of_requires += 1_u32
        when Alias
          @aliases[node.name.names] = node.value
        when Def, Macro
          @set_of_methods << node.name
          return false
        end
        true
      end
    end

    # The scalar types whose layout matches a 64-bit native build.
    private SCALARS = {"Bool", "Char", "Symbol", "Int8", "Int16", "Int32", "Int64",
                       "UInt8", "UInt16", "UInt32", "UInt64", "Float32", "Float64"}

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
      when SizeOf, AlignOf
        element = node.exp
        unless element.is_a?(Path) && element.names.size == 1 && SCALARS.includes?(element.names.first)
          node.raise "wasm32-gc does not support the memory layout of #{element}"
        end
      when InstanceSizeOf, InstanceAlignOf, OffsetOf
        node.raise "wasm32-gc does not support the memory layout of objects"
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
          if receiver.single?("Fiber") && !declared?(receiver)
            node.raise "wasm32-gc does not support fibers (Fiber.#{node.name})"
          end
          if @declarations.set_of_libraries.includes?(receiver.names) ||
             (receiver.single?("LibC") && !declared?(receiver))
            node.raise "wasm32-gc does not support lib calls (#{receiver}.#{node.name})"
          end
        elsif !receiver && node.name == "spawn" && !more_files? && !@declarations.set_of_methods.includes?("spawn")
          node.raise "wasm32-gc does not support fibers (spawn)"
        end
      when LibDef, Macro
        # The call site, rather than its C declaration, is the useful location.
        return false
      end
      true
    end

    # The program can give its own type the name of a refused one.
    private def declared?(path : Path) : Bool
      more_files? || @declarations.set_of_types.includes?(path.names)
    end

    # Another file can hold the declaration, but the compiler reads it after
    # this check. Semantic analysis then reports a name that no file declares.
    private def more_files? : Bool
      @declarations.count_of_requires > 1_u32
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
