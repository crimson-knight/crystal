class Foo(T, *U, V)
  def t
    {T, U, V}
  end
end

def method(x : Foo(*A)) forall A
  x.t
end

foo = Foo(Int32, Char, String, Bool).new
method(foo)
