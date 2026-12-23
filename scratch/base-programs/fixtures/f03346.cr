require "prelude"

class Foo
  @var : Var?

  def method1
    method2
  end

  def method2
    if var = @var
      var.method3
    end
  end

  def var=(@var)
  end
end

class Var
  def method3
    raise "OH NO"
  end
end

# method1 isn't marked as raise because @var's type isn't known yet
Foo.new.method1

foo = Foo.new
# This causes method2 to recompute, but method1 doesn't get notified
# that it might now raise
foo.var = Var.new
a = 1
begin
  foo.method1
rescue ex
  a = 2
end
a
