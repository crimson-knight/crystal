module Foo
  def foo
    1
  end
end

class Bar
  include Foo

  def foo
    2
  end
end

class Baz
  def foobar : Foo
    {{ @type }}
    Bar.new
  end
end

Baz.new.foobar.foo
