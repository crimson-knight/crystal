class Global
  @@value = 0

  def self.value
    @@value
  end

  def self.value=(@@value)
  end
end

class Foo
  def [](v)
    0
  end

  def []=(k, v)
  end
end

def foo
  Global.value &+= 1
  Foo.new
end

def bar
  Global.value &+= 10
  0
end

foo[bar] &+= 2

Global.value
