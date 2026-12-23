lib LibFoo
  fun foo(x : Int32)
end

class Foo
  def to_unsafe
    'a'
  end
end

->LibFoo.foo(Foo)
