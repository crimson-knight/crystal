require "prelude"

struct Nil; def to_i; 0; end; end

struct Char
  def to_i
    ord
  end
end

class Foo
  @x : Int32 | Char | Nil

  def foo(x)
    @x = x
    @x = @x || 1
  end

  def x
    @x
  end
end

f = Foo.new
f.foo 1
f.foo 'a'
f.x.to_i
