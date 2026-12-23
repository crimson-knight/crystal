lib LibFoo
  fun foo(x : Int32) : Float64
end

class Foo
  def to_unsafe
    1
  end
end

->LibFoo.foo(Foo)
