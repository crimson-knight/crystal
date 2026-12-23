# crystal: strict

module Crystal::WasmGC
  # A function return has no branch label. Only a void loop branch has no value.
  record ExitTarget, node : ASTNode, branch : Instructions?, result : Type?, cleanup_depth : UInt32, repeat : Bool
  record PendingExit, target : ExitTarget, slot : UInt32?
  record Cleanup, branch : Instructions, list_of_exits : Array(PendingExit)
  record YieldSite, block : Block, bindings : Hash(String, UInt32), owner : Type, variables : MetaVars?

  # The slot type is the join of all writes. A read can have a narrower type.
  class Frame
    getter list_of_locals = [] of Storage
    property bindings = {} of String => UInt32
    getter captured_slots = {} of UInt32 => UInt32
    getter types = {} of UInt32 => Type
    property variables : MetaVars?
    getter list_of_targets = [] of ExitTarget
    getter list_of_cleanups = [] of Cleanup
    getter list_of_yield_sites = [] of YieldSite

    property owner : Type
    property code = Instructions.new

    def initialize(@owner : Type, @parameter_count : UInt32)
    end

    # Records the handlers already enclosing this destination.
    def push_target(node : Def | Call | Block | While, branch : Instructions?, result : Type?, *, repeat : Bool = false) : Nil
      @list_of_targets << ExitTarget.new(node, branch, result, @list_of_cleanups.size.to_u32, repeat)
    end

    # Semantic targets are identities, even for two syntactically identical loops.
    def exit_target(node : ControlExpression, destination : ASTNode) : ExitTarget
      repeat = node.is_a?(Next) && destination.is_a?(While)
      @list_of_targets.reverse_each do |target|
        return target if target.node.same?(destination) && target.repeat == repeat
      end
      node.raise "wasm32-gc does not support an exit outside its active targets"
    end

    def reserve(storage : Storage = 0x6d_u8) : UInt32
      index = @parameter_count + @list_of_locals.size.to_u32
      @list_of_locals << storage
      index
    end

    def slot(identifier : String) : UInt32
      @bindings[identifier]? || raise CompilerError.new("wasm32-gc: missing binding #{identifier}")
    end
  end
end
