lib LibC
  fun foo(x : Int32, ...)
end

class Bar
end

class Foo
  def to_unsafe
    Bar.new
  end
end

LibC.foo 1, Foo.new
