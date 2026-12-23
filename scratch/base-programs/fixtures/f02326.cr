module Moo(T)
  def t
    T
  end
end

struct Tuple
  include Moo(Union(*T))

  def self.new(*args)
    args
  end
end

Tuple.new.t
