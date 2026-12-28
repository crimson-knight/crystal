# crystal: strict

# Compile this file as a separate program. Its counters observe the current
# thread's requests without changing the allocator in the rest of the suite.
require "prelude"
require "compiler/crystal/syntax"
require "compiler/crystal/frontend/ast_depth"

module GC
  @[ThreadLocal]
  @@requested_bytes = 0_u64

  def self.requested_bytes : UInt64
    @@requested_bytes
  end

  @[Override]
  def self.malloc(size : LibC::SizeT) : Void*
    @@requested_bytes += size.to_u64
    previous_def
  end

  @[Override]
  def self.malloc_atomic(size : LibC::SizeT) : Void*
    @@requested_bytes += size.to_u64
    previous_def
  end

  @[Override]
  def self.realloc(ptr : Void*, size : LibC::SizeT) : Void*
    # Charge the full request even if the allocation grows in place.
    @@requested_bytes += size.to_u64
    previous_def
  end
end

module Crystal
  module FrontendAstDepth
    private class Walker
      @@children = 0_u16

      @[Override]
      def visit(node : ASTNode) : Bool
        @@children += 1_u16
        previous_def
      end

      def self.measure(root : ASTNode) : UInt64
        @@children = 0_u16
        before = GC.requested_bytes
        FrontendAstDepth.check(root, "/app/budget.cr")
        requested = GC.requested_bytes - before
        raise "incomplete syntax traversal" unless @@children == 1_022_u16
        raise "missing allocation sample" if requested.zero?
        requested
      end
    end

    private def self.tree(depth : UInt8) : ASTNode
      return BoolLiteral.new(true) if depth <= 1_u8
      And.new(tree(depth - 1_u8), tree(depth - 1_u8))
    end

    def self.measure_walks : UInt64
      start = GC.requested_bytes
      memory = GC.malloc(1_023_u16)
      raise "missed allocation" unless GC.requested_bytes - start == 1_023_u64
      start = GC.requested_bytes
      GC.realloc(memory, 1_024_u16)
      raise "missed reallocation" unless GC.requested_bytes - start == 1_024_u64
      start = GC.requested_bytes
      GC.malloc_atomic(1_023_u16)
      raise "missed atomic allocation" unless GC.requested_bytes - start == 1_023_u64

      fixed_tree = tree(10_u8)
      check(BoolLiteral.new(true), "/app/warmup.cr")
      maximum = 0_u64
      512_u16.times do
        requested = Walker.measure(fixed_tree)
        maximum = requested if requested > maximum
      end
      maximum
    end
  end
end

Crystal::FrontendAstDepth.measure_walks
