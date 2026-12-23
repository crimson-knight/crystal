struct Tuple(*T)
  include Indexable(Union(*T))
end
