require "prelude"

class Object
  def foo
    bar(1)
  end

  def bar(x)
    1
  end
end

class SomeException < ::Exception
end

abstract class FooException < ::Exception
  def bar(io)
    bar2(nil, io)
  end
end

begin
rescue ex
  ex.foo
end

1
