module Moo
  def foo
    1
  end
end

module Boo
  include Moo
end

class Foo
  include Boo
end

Foo.new.foo
