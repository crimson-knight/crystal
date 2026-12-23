CONST = 1

class Foo
  CONST = 2.5_f32

  def foo
    CONST
  end
end

CONST
Foo.new.foo
