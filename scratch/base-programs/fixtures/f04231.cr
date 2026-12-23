class Foo
  def self.x
    1
  end
end

class Bar < Foo
  def self.x
    2
  end
end

class Baz < Foo
  def self.x
    3
  end
end

class Moo
  def initialize(@foo : Foo.class)
  end

  def foo
    @foo
  end
end

klass = Bar || Baz
Moo.new(klass).foo.x
