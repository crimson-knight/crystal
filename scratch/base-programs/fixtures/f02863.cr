class Bar
  def initialize(@bar : NoReturn)
  end

  def bar
    @bar
  end
end

def foo(&block : Bar ->)
  block
end

def method(bar)
  bar.bar
end

def baz(x)
end

foo do |bar|
  baz method(bar).baz
end
