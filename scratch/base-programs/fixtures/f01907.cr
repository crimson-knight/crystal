require "prelude"

class Foo
  getter :var

  def initialize
    @var = [1]
    @var.last
  end
end

f = Foo.new
f.var.last
