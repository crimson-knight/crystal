class Foo
  def initialize
    @x = Bar.default_instance
  end

  def x
    @x
  end
end

class Bar
  DEFAULT = new

  def self.default_instance
    DEFAULT
  end
end

Foo.new.x
