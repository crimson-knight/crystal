class Foo
  def self.foo
    1
  end
end

class Bar < Foo
  def self.foo
    1.5
  end
end

f = Foo.new || Bar.new
f.class.foo
