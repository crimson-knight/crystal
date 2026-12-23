class Foo(T)
  def initialize(@x : T)
  end
end

instance_sizeof(Foo(Int32))
