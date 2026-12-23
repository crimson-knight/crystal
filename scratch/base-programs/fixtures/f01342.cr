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
    new
  end

  def self.new
    1
  end
end

Foo.new.x
