class Global
  @@x = 1

  def self.x=(@@x)
  end

  def self.x
    @@x
  end
end

class Foo
  def foo
    Global.x = 2
  end
end

class Bar(T) < Foo
  def foo
    super
  end
end

b = Bar(Int32).new
b.foo

Global.x
