lib LibC
  fun foo(x : Int32) : Int32
end

class Foo
  def to_unsafe
    'a'
  end
end

LibC.foo Foo.new
