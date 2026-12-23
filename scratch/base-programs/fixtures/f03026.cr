class Foo
  def self.foo
    1
  end
end

class Bar < Foo
  def self.foo
    2
  end
end

f = Bar.new || Foo.new
f.class.foo
