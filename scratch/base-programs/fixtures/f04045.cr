class Foo(T)
  def initialize(@x : T)
  end
end

instance_alignof(Foo(Int32))
