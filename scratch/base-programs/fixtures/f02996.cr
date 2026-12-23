class Foo
  def initialize(@x : Bar)
  end
  def x=(@x : Baz); end
end

class Bar; end
class Baz; end

f = Foo.new(Bar.new)
f.x = Baz.new
1
