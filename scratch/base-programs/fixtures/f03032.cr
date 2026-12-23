class Class
  def bar
    123
  end
end

class Foo
  def test
    Foo.class
  end
end

x = Foo.new.test
x.bar
