module Moo
end

class Foo
end

class Bar < Foo
  include Moo
end

class Baz < Foo
  include Moo
end

f = Bar.new || Baz.new
if f.is_a?(Moo)
  g = f
  1
else
  2
end
