class Foo
  def foo
    1
  end
end

module Moo
  def foo
    2
  end
end

class Bar < Foo
  include Moo
end

class Baz < Bar
end

{{ Baz.overrides?(Foo, "foo") }}
