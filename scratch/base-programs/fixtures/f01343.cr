class Foo
  def initialize
    @x = Bar.default
  end

  def x
    @x
  end
end

class Bar
  def self.default
    Bar.default2
  end

  def self.default2
    Bar.default
  end
end

Foo.new.x
