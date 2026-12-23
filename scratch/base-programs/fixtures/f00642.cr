CONST = 1

class Foo
  CONST = 2.5

  def foo
    CONST
  end
end

Foo.new.foo
