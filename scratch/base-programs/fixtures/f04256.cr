require "prelude"
def foo; with 1 yield; end

class Foo
  def test
    foo do
      self.succ
    end
  end

  def succ
    10
  end
end

Foo.new.test
