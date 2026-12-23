class T; end

class U; end

class Foo(T)
  def initialize(@x : T)
  end

  def foo(&block : T -> U) forall U
    {yield(@x), U}
  end
end

Foo.new(1).foo { |x| {x, x} }
