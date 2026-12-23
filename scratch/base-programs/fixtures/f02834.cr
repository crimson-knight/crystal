struct Nil; def to_i!; 0; end; end

class Foo
  def do; yield; end
end
class Bar < Foo
end

class Global
  @@x = 0

  def self.x=(@@x)
  end

  def self.x
    @@x
  end
end

struct Int
  def foo
    x = Foo.new
    x = Bar.new
    x.do { Global.x = self }
  end
end

123.foo
Global.x.to_i!
