class Foo
  def initialize
    @x = 1; @x = 1.1
  end
  def foo
    {{ @type.instance_vars.first.type.union? }}
  end
end
Foo.new.foo
