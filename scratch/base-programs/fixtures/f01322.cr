class Bar
end

def bar : Bar
  Bar.new
end

class Foo
  def initialize
    @bar = ::bar
  end

  def bar
    @bar
  end
end

Foo.new.bar
