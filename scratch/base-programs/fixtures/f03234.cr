class Foo
  def initialize(x)
  end
end

class Bar
  def initialize(x)
  end
end

class Box
  @elem : Foo | Bar | Nil

  def set(elem)
    @elem = elem
  end

  def get
    @elem
  end
end

def foo
  exps = Box.new
  sub = foo
  t = Foo.new(sub) || Bar.new(sub)
  exps.set t
  exps.get || 1
end

false && foo
