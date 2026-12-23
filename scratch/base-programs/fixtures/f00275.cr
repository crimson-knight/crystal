require "prelude"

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

foo do |bar|
  method(bar).baz
end
