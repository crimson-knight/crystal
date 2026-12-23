lib LibC
  fun foo(x : Int32 -> Int32) : Float64
end

class Foo
  def self.callback(x)
    x + 1
  end
end

LibC.foo ->Foo.callback
