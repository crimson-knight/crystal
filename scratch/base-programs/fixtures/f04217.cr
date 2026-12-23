class Base
  def self.foo
    1
  end
end

class Foo < Base
end

class Bar < Foo
  def self.foo
    2
  end
end

(Foo.new || Base.new).class.foo
