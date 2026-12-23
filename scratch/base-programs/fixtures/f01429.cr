class Foo
  def initialize(x : String)
    x = 1
    @x = x
  end
end

Foo.new "foo"
