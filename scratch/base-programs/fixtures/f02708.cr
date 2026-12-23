class Foo
  @parent : self?

  def parent
    @parent
  end
end

class Bar
  def initialize(@parent : Foo)
  end

  def parent
    @parent
  end
end

a = Foo.new
b = Bar.new(a)
while b = b.parent
  break if 1 == 1
end
b
