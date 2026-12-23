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
      return nil
    end
    1
  end
end

Foo.new.x
