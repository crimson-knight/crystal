struct Int32
  def foo
    10.5
  end
end

class Foo(T)
  def initialize(x : T)
    @x = x
  end
end

def bar(&block : Int32 -> U) forall U
  Foo(U).new(yield 1)
end

bar { |x| x.foo }
