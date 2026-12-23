class Object
  def method(other : Reference)
    1
  end

  def method(other)
    2
  end
end

module Moo
end

class Foo
  include Moo
end

struct Bar
  include Moo
end

x = Bar.new
y = x.as(Moo)

x.method(y)
