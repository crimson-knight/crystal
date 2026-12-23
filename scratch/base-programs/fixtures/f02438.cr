class Base
  def foo
    1
  end
end

class Foo < Base
end

class Bar < Foo
  def foo
    super
  end
end

Bar.new.foo
