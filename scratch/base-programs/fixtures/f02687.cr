module Foo
  def foo(x); end # Warning: positional parameter 'x' corresponds to parameter 'y' of the overridden method Bar#foo(y), which has a different name and may affect named argument passing
end

module Bar
  include Foo
  abstract def foo(y)
end

module Baz
  include Bar
end
