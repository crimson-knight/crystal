module Moo
  def bar
    10
  end
end

class Foo
  include Moo
end

struct Bar
  include Moo
end

def moo
  (Foo.new || Bar.new).as(Moo)
end

moo = moo()
nilable = moo || nil
if nilable
  nilable.bar
else
  20
end
