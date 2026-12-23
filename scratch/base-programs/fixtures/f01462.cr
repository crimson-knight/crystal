class Foo
  def initialize(@x : Int32)
  end
end

a = Foo.new(1) || 1
if a.is_a?(Foo)
  a
end
