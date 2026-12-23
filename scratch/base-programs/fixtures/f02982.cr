module Dexable(T)
  def dex
    42
  end
end

struct Uple(T)
  extend Dexable(Uple(String))
  include Dexable(T)
end

class Foo
  def initialize(@args : Dexable(String))
  end

  def args
    @args
  end
end

Foo.new(Uple(String).new).args.dex

