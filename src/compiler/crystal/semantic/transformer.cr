require "../syntax/transformer"

module Crystal
  class Transformer
    def transform(node : MetaVar | MetaMacroVar | Primitive | TypeFilteredNode | TypeLimitedNode | TupleIndexer | TypeNode | AssignWithRestriction | YieldBlockBinder | BlockInstanceWatcher | MacroId | Unreachable | ReleasedBody | ErasedTypeVar) : ASTNode
      node
    end

    def transform(node : FileNode)
      node.node = node.node.transform self
      node
    end
  end
end
