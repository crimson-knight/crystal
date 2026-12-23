class Bar
  def self.bar : Bar
    Bar.new
  end
end

class Foo(T)
  def initialize
    @bar = Bar.bar
  end

  def bar
    @bar
  end
end

Foo(Int32).new.bar
