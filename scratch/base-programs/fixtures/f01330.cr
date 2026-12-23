class Bar
  def self.bar(x : Int32) : Bar
    Bar.new
  end

  def self.bar(x : Float64) : ::Bar
    Bar.new
  end

  def self.bar(x : String) : self
    Bar.new
  end
end

class Foo
  def initialize(x)
    @bar = Bar.bar(x)
  end

  def bar
    @bar
  end
end

Foo.new(1).bar
