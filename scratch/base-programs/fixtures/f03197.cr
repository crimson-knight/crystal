require "prelude"

class Foo
  def self.one
    TWO.two { three }
    self
  end

  def self.three
    1 + 2
  end

  def two(&block)
    block
  end
end

ONE = Foo.one
TWO = Foo.new

ONE.three
