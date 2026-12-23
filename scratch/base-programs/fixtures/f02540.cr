require "prelude"

abstract class Foo
  def clone
    self.class.allocate
  end

  def to_s
    "Foo"
  end
end

class Bar < Foo
  def to_s
    "Bar"
  end
end

class Baz < Foo
  def to_s
    "Baz"
  end
end

a = [Bar.new, Baz.new] of Foo
b = a.map { |e| e.clone }
