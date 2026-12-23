class Bar
  def self.bar : Bar
    Bar.new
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
