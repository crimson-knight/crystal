class Bar(T)
  def self.bar : self
    Bar(T).new
  end
end

class Foo
  def initialize
    @bar = Bar(Int32).bar
  end

  def bar
    @bar
  end
end

Foo.new.bar
