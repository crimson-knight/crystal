class Foo
  @@default = Foo.new

  def initialize(@attr)
  end
end

Foo.new("aaaa")
