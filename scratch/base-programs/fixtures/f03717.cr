module Moo
end

struct Bool
  include Moo
end

class Foo
  include Moo
end

Foo.new
a = false.as(Moo)
if a
  1
else
  2
end
