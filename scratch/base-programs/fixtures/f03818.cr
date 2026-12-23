require "prelude"

class Object
  def try
    yield self
  end
end

class Foo
end

x = Foo.new.as(Int32 | Foo)
x.try &.as?(Foo)
