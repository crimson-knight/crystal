class Reference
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

class Bar
  include Moo
end

x = Foo.new
y = x.as(Moo)

x.method(y)
