lib LibC
  fun foo(x : Int32) : Int32
end

class Foo
  def to_unsafe
    1
  end
end

LibC.foo Foo.new
