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
    if 1 == 2
      a = 1
      return a
    else
      1
    end
  end
end

Foo.new.x
