class Object; def not_nil!; self; end; end

struct Foo
  def initialize(@x : Int32)
  end

  def x
    @x
  end
end

def foo
  $~ = Foo.new(123)
end

foo

v = $~
if v
  v.x
else
  456
end
