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

(Foo.new || Bar.new).class.foo
