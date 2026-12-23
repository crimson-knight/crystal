lib LibFoo
  fun foo(x : Int32) : Float64
end

class Foo
  def to_i32!
    1 + 'a'
  end
end

LibFoo.foo Foo.new
