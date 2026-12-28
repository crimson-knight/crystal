module Crystal
  class Program
    # Drops the bodies of untyped method and macro definitions once semantic
    # analysis is complete and only codegen remains.
    #
    # Every call is typed against a *clone* of the untyped def
    # (see `Call#prepare_typed_def_with_args`), and codegen only reads typed
    # defs, so the original bodies are dead weight from here on. In a large
    # app they are a sizeable part of the heap (macro-generated methods for
    # 300 Grant models: about 0.9 GB of a 6.7 GB live heap).
    #
    # `External` defs (`fun` declarations, including `fun`s with a Crystal
    # body) are typed in place and code-generated directly, so they are kept.
    #
    # It also drops the type-inference edges of instance, class and global
    # vars and the calls waiting for new subclasses. They reach into every
    # method body, so without this no typed body could be freed during
    # codegen (see `CodeGenVisitor#release_typed_bodies?`).
    #
    # Must only be called when nothing will run semantic analysis on this
    # program again. Returns the number of bodies released.
    #
    # With *main_node* (the program as semantic analysis returned it) it
    # also drops the type-inference edges of every node codegen will read
    # (see `InferenceEdgeReleaser`).
    def release_semantic_only_data(main_node : ASTNode? = nil) : Int32
      released = 0
      visited = Set(UInt64).new
      edge_releaser = main_node && InferenceEdgeReleaser.enabled? ? InferenceEdgeReleaser.new(self) : nil
      release_semantic_only_data(self, visited, edge_releaser) { released += 1 }
      # Private top-level defs live in the module of their file.
      file_modules.each_value do |file_module|
        release_semantic_only_data(file_module, visited, edge_releaser) { released += 1 }
      end
      # A top-level variable keeps its edge to `nil_var`: codegen starts such
      # a variable as nil (`CodeGenVisitor#bound_to_mod_nil?`), and without the
      # edge it would read whatever the stack held.
      vars.each_value &.release_bindings(nil_var)
      if edge_releaser && main_node
        edge_releaser.release(main_node)
        class_var_initializers.each do |initializer|
          edge_releaser.release(initializer.node)
          edge_releaser.release(initializer.meta_vars)
        end
        file_modules.each_value do |file_module|
          file_module.vars?.try { |file_vars| edge_releaser.release(file_vars) }
        end
        # The text of every macro expansion: large strings that only an
        # error message would read from here on.
        virtual_files.each &.release_source
        @last_inference_edge_releaser = edge_releaser
      end
      released
    end

    # The releaser the last `#release_semantic_only_data` ran, for its
    # counters.
    getter last_inference_edge_releaser : InferenceEdgeReleaser?

    private def release_semantic_only_data(type : Type, visited : Set(UInt64), edge_releaser : InferenceEdgeReleaser?, &on_release : ->) : Nil
      return unless visited.add?(type.object_id)

      if type.is_a?(ModuleType)
        type.defs.try &.each_value do |list|
          list.each do |def_with_metadata|
            untyped_def = def_with_metadata.def
            next if untyped_def.is_a?(External)
            # A body out of memory is let go without parsing it again, except
            # the `initialize` of a struct: it is parsed again for its
            # `Def#argument_assigns`, which code generation reads (see
            # `CodeGenVisitor#static_class_var_value`); it is small.
            if untyped_def.lazy_body?
              untyped_def.release_body(keep_argument_assigns: type.struct?)
              on_release.call
              next
            end
            next if untyped_def.body.is_a?(Primitive) || untyped_def.body.is_a?(Nop)
            untyped_def.release_body(keep_argument_assigns: type.struct?)
            on_release.call
          end
        end
        type.macros.try &.each_value do |list|
          list.each do |macro_definition|
            next if macro_definition.body.is_a?(Nop)
            macro_definition.body = Nop.new
            on_release.call
          end
        end
      end

      if type.is_a?(InstanceVarContainer)
        type.@instance_vars.try &.each_value &.release_bindings
      end
      if type.is_a?(ClassVarContainer)
        type.@class_vars.try &.each_value &.release_bindings
      end
      type.release_subclass_observers if type.is_a?(SubclassObservable)

      if edge_releaser
        if type.is_a?(DefInstanceContainer)
          type.@def_instances.try &.each_value { |typed_def| edge_releaser.release(typed_def) }
          # A def typed for calls with a block belongs to those calls from
          # here on: it is freed with the last body that calls it.
          type.release_block_def_instances
        end
        if type.is_a?(InstanceVarInitializerContainer)
          type.instance_vars_initializers.try &.each do |initializer|
            edge_releaser.release(initializer.value)
            edge_releaser.release(initializer.meta_vars)
          end
        end
        if type.is_a?(Const)
          edge_releaser.release(type.value)
          type.fake_def.try { |fake_def| edge_releaser.release(fake_def) }
          type.visitor = nil
        end
      end

      if type.is_a?(GenericType)
        type.each_instantiated_type { |instance| release_semantic_only_data(instance, visited, edge_releaser, &on_release) }
      end
      type.types?.try &.each_value { |nested| release_semantic_only_data(nested, visited, edge_releaser, &on_release) }
      release_semantic_only_data(type.metaclass, visited, edge_releaser, &on_release) unless type.metaclass?

      # A virtual type holds typed defs of its own (the ones called on it).
      if virtual_type = type.existing_virtual_type
        release_semantic_only_data(virtual_type, visited, edge_releaser, &on_release)
      end
    end
  end

  # Drops the type-inference edges (dependencies and observers) of the nodes
  # codegen will read, and the visitors that typed them, once semantic
  # analysis is complete.
  #
  # Codegen reads the type of a node, never its edges. The edges tie the
  # program into one web: a call observes the defs it resolved to, a variable
  # observes every value assigned to it, and each call keeps the visitor that
  # typed it, which keeps the variables and filters of its whole method. As
  # long as they exist, the body of a method whose function has been
  # generated stays reachable from the methods that call it and from the
  # methods it calls, so `CodeGenVisitor#release_typed_bodies?` frees almost
  # nothing: measured on a program of 300 Grant models, 3.2 GB of the 3.5 GB
  # that type inference left were still live when IR generation ended
  # (notes/peak-heap.md).
  #
  # Two edges are kept because codegen reads them: a local variable that
  # depends on `Program#nil_var` (`CodeGenVisitor#bound_to_mod_nil?`), and a
  # call to a lib variable, which depends on its `External`.
  #
  # `CRYSTAL_RELEASE_INFERENCE_EDGES=0` turns the releaser off.
  class InferenceEdgeReleaser < Visitor
    # How many nodes and typed defs had their edges dropped.
    getter released_node_count = 0_i64
    getter released_def_count = 0

    @list_of_pending_defs = [] of Def
    @seen_def_ids = Set(UInt64).new
    @nil_var : ASTNode

    def self.enabled? : Bool
      ENV["CRYSTAL_RELEASE_INFERENCE_EDGES"]? != "0"
    end

    def initialize(program : Program)
      @nil_var = program.nil_var
    end

    # Releases *node*, everything below it, and every typed def its calls
    # resolved to.
    def release(node : ASTNode) : Nil
      if node.is_a?(Def)
        enqueue(node)
      else
        node.accept(self)
      end
      # Typed defs are released from a list, not by recursion: a chain of
      # calls can be as long as the program.
      while typed_def = @list_of_pending_defs.pop?
        @released_def_count += 1
        typed_def.accept(self)
      end
    end

    def release(meta_vars : MetaVars) : Nil
      meta_vars.each_value do |meta_var|
        meta_var.release_bindings(@nil_var)
        @released_node_count += 1
      end
    end

    private def enqueue(typed_def : Def) : Nil
      @list_of_pending_defs << typed_def if @seen_def_ids.add?(typed_def.object_id)
    end

    # A node that was replaced (an expanded literal or macro call, a
    # rewritten `is_a?`) is released through its replacement only: that is
    # what codegen reads, and the replacement shares nodes with the original,
    # so walking both would visit a chain of nested expansions once per path.
    def visit(node : ASTNode) : Bool
      node.release_bindings
      @released_node_count += 1
      if node.is_a?(ExpandableNode)
        return release_replacement(node.expanded)
      end
      true
    end

    # Releases *replacement* if there is one. Returns whether the children
    # of the replaced node must be walked.
    private def release_replacement(replacement : ASTNode?) : Bool
      return true unless replacement

      replacement.accept(self)
      false
    end

    def visit(node : Def) : Bool
      node.release_bindings
      @released_node_count += 1
      node.vars.try { |vars| release(vars) }
      # The record of the calls that share this def keeps each call and its
      # block, and with them the bodies those blocks are in.
      node.block_instance = nil
      true
    end

    def visit(node : Call) : Bool
      first_dependency = node.dependencies.first?
      node.release_bindings(first_dependency.is_a?(External) ? first_dependency : nil)
      node.release_inference_state
      @released_node_count += 1
      node.each_target_def { |target_def| enqueue(target_def) }
      release_replacement(node.expanded)
    end

    def visit(node : Block) : Bool
      node.release_bindings
      @released_node_count += 1
      node.vars.try { |vars| release(vars) }
      node.after_vars = nil
      node.binder = nil
      # Codegen reads the block or the proc literal made from it, depending
      # on the def that is called.
      node.fun_literal.try &.accept(self)
      true
    end

    def visit(node : While) : Bool
      node.release_bindings
      @released_node_count += 1
      node.break_vars = nil
      true
    end

    def visit(node : Path) : Bool
      node.release_bindings
      @released_node_count += 1
      release_replacement(node.syntax_replacement)
    end

    def visit(node : IsA) : Bool
      node.release_bindings
      @released_node_count += 1
      release_replacement(node.syntax_replacement)
    end

    def visit(node : Yield) : Bool
      node.release_bindings
      @released_node_count += 1
      release_replacement(node.expanded)
    end

    def visit(node : ProcPointer) : Bool
      node.release_bindings
      @released_node_count += 1
      release_replacement(node.expanded)
    end

    def visit(node : Primitive) : Bool
      node.release_bindings
      @released_node_count += 1
      node.extra.try &.accept(self)
      true
    end
  end

  abstract class Type
    # :nodoc:
    def release_after_codegen_references : Nil
    end
  end

  module DefInstanceContainer
    # :nodoc:
    def release_def_instances_after_codegen : Nil
      @def_instances = nil
    end
  end

  module InstanceVarContainer
    # :nodoc:
    def release_instance_vars_after_codegen : Nil
      @instance_vars = nil
    end
  end

  module ClassVarContainer
    # :nodoc:
    def release_class_vars_after_codegen : Nil
      @class_vars = nil
    end
  end

  module InstanceVarInitializerContainer
    # :nodoc:
    def release_instance_vars_initializers_after_codegen : Nil
      @instance_vars_initializers = nil
    end
  end

  module GenericType
    # :nodoc:
    def release_generic_type_after_codegen : Nil
      @generic_types = nil
      @type_parameters = nil
    end
  end

  abstract class NamedType
    # :nodoc:
    def release_after_codegen_references : Nil
      super
      @types = nil
      @locations = nil
    end
  end

  abstract class ModuleType
    # :nodoc:
    def release_after_codegen_references : Nil
      super
      @defs = nil
      @macros = nil
      @hooks = nil
      @parents = nil
    end
  end

  class NonGenericModuleType
    # :nodoc:
    def release_after_codegen_references : Nil
      super
      @including_types = nil
    end
  end

  class FileModule
    # :nodoc:
    def release_after_codegen_references : Nil
      super
      @vars = nil
    end
  end

  class GenericModuleType
    # :nodoc:
    def release_after_codegen_references : Nil
      super
      @including_types = nil
    end
  end

  abstract class GenericInstanceType
    # :nodoc:
    def release_after_codegen_references : Nil
      super
      @parents = nil
      @generic_parents = nil
      @type_vars.clear
    end
  end

  class GenericClassInstanceType
    # :nodoc:
    def release_after_codegen_references : Nil
      super
      @metaclass = nil
    end
  end

  class GenericModuleInstanceType
    # :nodoc:
    def release_after_codegen_references : Nil
      super
      @including_types = nil
    end
  end

  abstract class ClassType
    # :nodoc:
    def release_after_codegen_references : Nil
      super
      @subclasses.clear
      @superclass = nil
      @metaclass = nil
    end
  end

  class NamedTupleType
    # :nodoc:
    def release_after_codegen_references : Nil
      super
      @instantiations.clear
    end
  end

  abstract class UnionType
    # :nodoc:
    def release_after_codegen_references : Nil
      super
      @union_types.clear
      @parents = nil
      @metaclass = nil
    end
  end

  class VirtualType
    # :nodoc:
    def release_after_codegen_references : Nil
      super
      @metaclass = nil
    end
  end

  class Const
    # :nodoc:
    def release_after_codegen_references : Nil
      super
      @value = Nop.new
      @declared_type = nil
      @fake_def = nil
      @visitor = nil
    end
  end

  class Program
    # Severs outgoing references across the typed program graph right after
    # `Codegen (crystal)` when the caller discards `Program` and the AST.
    #
    # Boehm GC scans stacks and registers conservatively, so a single stale
    # pointer on a background fiber's stack (for example, `signal-loop` after
    # handling `SIGCHLD` from a macro run) pointing into any `Type`, `Def`, or
    # `Program` would otherwise keep the entire front-end graph alive. Clearing
    # top-level tables and per-type edges turns any conservative false hit into
    # a few isolated objects, so the collector reclaims and unmaps the rest of
    # the front-end heap before LLVM optimizes and emits object files.
    #
    # The `Program` object itself often stays reachable after this: every type
    # keeps `@program`, and top-level defs and calls keep it as owner and
    # scope, so a false hit on any of them reaches it. What stays is this
    # emptied object and the few objects on the path to it (issue #462).
    #
    # Must only be called when nothing will read this `Program` again.
    def release_after_codegen : Nil
      visited = Set(UInt64).new
      release_type_graph(self, visited)
      @file_modules.each_value { |file_module| release_type_graph(file_module, visited) }
      @unions.each_value { |union_type| release_type_graph(union_type, visited) }

      @file_modules.clear
      @unions.clear
      @vars = MetaVars.new
      @virtual_files.clear
      @symbols.clear
      @requires.clear
      @file_dependencies.clear
      @splat_expansions.clear
      @after_inference_types.clear
      @const_slices.clear
      @const_initializers.clear
      @class_var_initializers.clear
      @predefined_constants.clear
      {% unless flag?(:without_llvm) %}
        @compiled_macros_cache.clear
      {% end %}
      @temp_vars.clear
      @macro_types.clear
      @finished_hooks.clear
      @declared_defs_to_check.clear
      @erased_type_vars_by_instance.clear
      @erased_instances_without_subclasses.clear
      @refused_erased_instances.clear
      @generic_bounds.clear
      @generic_type_once_scans.clear
      @generic_type_once_warned.clear
      @type_once_union_forwards.clear
      @strict_files.clear
      @strict_directories.clear
      @strict_marker_by_file.clear
      @pre_parsed_files = nil
      @last_inference_edge_releaser = nil
      @macro_source_store = nil
      @cleanup_transformer = nil
      @literal_expander = nil
      @nil_var = nil
      @instantiation_records = nil
      @strict_tool_recorder = nil
      @source_overrides = nil
      {% unless flag?(:without_llvm) %}
        @dispatch_prune = nil
        @ir_skip = nil
        @owner_shape_walk_cache = nil
        @stable_numbering = nil
        @llvm_id = nil
        @compiler = nil
        @infer_reuse_replaced_def_ids.clear
      {% end %}
      @string_pool = StringPool.new
    end

    private def release_type_graph(type : Type, visited : Set(UInt64)) : Nil
      return unless visited.add?(type.object_id)

      if type.is_a?(GenericType)
        type.each_instantiated_type { |instance| release_type_graph(instance, visited) }
      end
      type.types?.try &.each_value { |nested| release_type_graph(nested, visited) }
      release_type_graph(type.metaclass, visited) unless type.metaclass?
      if virtual_type = type.existing_virtual_type
        release_type_graph(virtual_type, visited)
      end
      if type.is_a?(ClassType)
        type.subclasses.each { |sub| release_type_graph(sub, visited) }
      end

      type.release_def_instances_after_codegen if type.is_a?(DefInstanceContainer)
      type.release_instance_vars_after_codegen if type.is_a?(InstanceVarContainer)
      type.release_class_vars_after_codegen if type.is_a?(ClassVarContainer)
      type.release_instance_vars_initializers_after_codegen if type.is_a?(InstanceVarInitializerContainer)
      type.release_generic_type_after_codegen if type.is_a?(GenericType)
      type.release_after_codegen_references
    end
  end
end
