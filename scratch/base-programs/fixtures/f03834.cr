class Global
  @@value = 0

  def self.value
    @@value
  end

  def self.value=(@@value)
  end
end

class Foo
  def bar=(bar)
  end

  def bar
    0
  end
end

def foo
  Global.value &+= 1
  Foo.new
end

foo.bar &+= 2

Global.value
