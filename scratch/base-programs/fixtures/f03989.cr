class Foo
end

class Bar < Foo
  def foo
    1
  end
end

class Bar2 < Bar
end

class Other
end

class Sub < Other
  def foo
    3
  end
end

class Sub2 < Sub
  def foo
    4
  end
end

foo = Sub2.new || Bar.new || Bar2.new || Sub.new || Sub2.new
foo.responds_to?(:foo)
