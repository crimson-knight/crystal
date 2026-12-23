class Bar(T)
  def self.bar : Int32
    1
  end
end

class Foo
  def initialize
    @bar = Bar.bar
  end

  def bar
    @bar
  end
end

Foo.new.bar
