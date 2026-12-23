abstract class Foo(T)
  abstract def foo : T
end

class Bar < Foo(Int32)
  def foo : Int32
    1
  end
end
