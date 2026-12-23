module Foo(T)
  def foo(x : T)
    bar(x)
  end
end

class Bar
  include Foo(Int32)
  include Foo(String)

  def bar(x : Int32)
    1
  end

  def bar(x : String)
    "a"
  end
end

Bar.new.foo(1 || "hello")
