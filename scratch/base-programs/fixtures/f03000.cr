class Foo
  def initialize(@x : Int32)
  end
end

foo = Foo.new(1)
foo.@x
