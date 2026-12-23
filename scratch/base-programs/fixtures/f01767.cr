module Foo(T)
  def foo
    1
  end
end

class Bar
  include Foo(Int32)

  def foo
    super
  end
end

Bar.new.foo
