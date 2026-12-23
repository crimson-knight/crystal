class Foo(X)
  def initialize(x : X)
    @x = x
  end
end

def foo(x : U, &block: U -> T) forall T, U
  Foo(T).new(yield x)
end

a = foo(1) do |x|
  10.5
end
