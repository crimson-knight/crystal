class Foo
  def initialize
    @x = Bar.create
  end

  def x
    @x
  end
end

class Bar
  def self.create
    new
  end
end

Foo.new.x
