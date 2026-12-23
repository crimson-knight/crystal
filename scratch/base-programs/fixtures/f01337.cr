class Foo
  def initialize
    @x = Bar.default_num
  end

  def x
    @x
  end
end

class Bar
  def self.default_num
    1
  end
end

Foo.new.x
