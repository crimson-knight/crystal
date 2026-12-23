module Mod
  def foo(&block : Int32 -> T) forall T
    block
  end
end

class Foo(T)
  include Mod
end

Foo(Int32).new.foo { |x| x.to_f }
