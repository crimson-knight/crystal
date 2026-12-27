# crystal: strict

# Tracks the state of functions being lowered to WebAssembly GC.
module Crystal::WasmGC
  # :nodoc:
  # Identifies a return or branch destination and its enclosing handler count.
  # Uses a nil branch for a function return and a nil result for a void branch.
  record ExitTarget, node : ASTNode, branch : Instructions?, result : Type?, cleanup_depth : UInt32, repeat : Bool
  # :nodoc:
  # Holds the place across cleanups and records whether leaving it transfers a value.
  record PendingExit, target : ExitTarget, slot : UInt32?, copy_result : Bool
  # A local, a captured cell, or a field of an already evaluated receiver.
  # A field address stores its layout and field indexes in that order.
  record ValueHome, slot : UInt32, type : Type, field : {UInt32, UInt32}?
  # A conditional or handler can finish in several places. Zero selects
  # the saved value. The other choices select the live homes in order.
  record DeferredRead, selector : UInt32, list_of_homes : Array(ValueHome)
  # :nodoc:
  # Groups exits that resume after the same ensure body.
  record Cleanup, branch : Instructions, list_of_exits : Array(PendingExit), body : ASTNode
  # :nodoc:
  # Preserves the caller's bindings and receiver type while inlining a yielding call.
  record YieldSite, block : Block, bindings : Hash(String, UInt32), owner : Type, variables : MetaVars?, list_of_inlined_methods : Array(Def)

  # Tracks local slots, lexical scopes and active branches for one function.
  # A captured receiver can have a separate entry snapshot. Its ordinary
  # binding continues to designate the live receiver in the method.
  class Frame
    # Returns local storage types in allocation order, excluding parameters.
    getter list_of_locals = [] of Storage
    # Maps names in the active scope to zero-based local indices.
    property bindings = {} of String => UInt32
    # Maps captured local indices to their cell type indices.
    getter captured_slots = {} of UInt32 => UInt32
    # Records late payload reads by the slot that keeps the original tag.
    getter deferred_reads = {} of UInt32 => DeferredRead
    # An absent key has no writes. A nil entry has writes but no known body.
    @proc_literals = {} of UInt32 => ProcLiteral?
    # Maps each lexical receiver slot to the copy its procs share.
    getter self_copies = {} of UInt32 => UInt32
    # Returns the joined Crystal type of all writes to each bound slot.
    getter types = {} of UInt32 => Type
    # Holds the semantic variables of the active scope, if available.
    property variables : MetaVars?
    # Returns active exit destinations in nesting order.
    getter list_of_targets = [] of ExitTarget
    # Returns enclosing ensure handlers in nesting order.
    getter list_of_cleanups = [] of Cleanup
    # Returns the lexical block sites of active inlined calls.
    getter list_of_yield_sites = [] of YieldSite
    # Holds the methods whose bodies enclose the current expression because a
    # block made their call inline. Entering one of them again never ends.
    property list_of_inlined_methods = [] of Def

    # Holds the Crystal type of the current receiver.
    property owner : Type
    # Holds the instruction sequence currently receiving code.
    property code = Instructions.new

    # Starts a frame with *parameter_count* slots reserved for parameters.
    def initialize(@owner : Type, @parameter_count : UInt32)
    end

    # Records the first proc assignment to *slot*. Only a single literal
    # *expression* identifies a body. Any further assignment invalidates it.
    def record_proc_assignment(slot : UInt32, expression : ASTNode) : Nil
      @proc_literals[slot] = @proc_literals.has_key?(slot) ? nil : expression.as?(ProcLiteral)
    end

    # Returns the single known body for *slot* unless a closure can replace it.
    def known_proc_literal(slot : UInt32) : ProcLiteral?
      @proc_literals[slot]? unless @captured_slots.has_key?(slot)
    end

    # Registers a destination at the current handler depth. Marks a loop
    # continuation with *repeat* to distinguish it from a loop exit.
    def push_target(node : Def | Call | Block | While, branch : Instructions?, result : Type?, *, repeat : Bool = false) : Nil
      @list_of_targets << ExitTarget.new(node, branch, result, @list_of_cleanups.size.to_u32, repeat)
    end

    # Returns the innermost target matching *destination* by identity.
    # Raises `TypeException` if the exit has no active destination.
    def exit_target(node : ControlExpression, destination : ASTNode) : ExitTarget
      repeat = node.is_a?(Next) && destination.is_a?(While)
      @list_of_targets.reverse_each do |target|
        return target if target.node.same?(destination) && target.repeat == repeat
      end
      node.raise "wasm32-gc does not support an exit outside its active targets"
    end

    # Allocates one local and returns its zero-based index after the parameters.
    def reserve(storage : Storage = 0x6d_u8) : UInt32
      index = @parameter_count + @list_of_locals.size.to_u32
      @list_of_locals << storage
      index
    end

    # Returns the zero-based local index for *identifier*. Raises `Unsupported`
    # if the active scope has no such binding.
    def slot(identifier : String) : UInt32
      @bindings[identifier]? || raise Unsupported.new("variable #{identifier} outside its scope")
    end
  end
end
