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

(Bar.new || Foo.new).class.foo
