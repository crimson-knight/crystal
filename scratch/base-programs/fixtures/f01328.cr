class Baz
end

class Bar
  def self.bar : Baz
    Baz.new
  end

  def self.bar(x) : Bar
    Bar.new
  end

  def self.bar(x) : Baz
    yield
    Bar.new
  end
end

class Foo
  def initialize
    @bar = Bar.bar(1)
  end

  def bar
    @bar
  end
end

Foo.new.bar
