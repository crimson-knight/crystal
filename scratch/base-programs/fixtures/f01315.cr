class Bar(T)
end

class Foo(T)
  def initialize
    @bar = Bar.new
  end

  def bar
    @bar
  end
end

Foo(Int32).new.bar
