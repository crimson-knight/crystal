struct Foo::Test(T)
  def initialize(@test : Foo::Test(T)?)
  end
end

Foo::Test(Int32).new(Foo::Test(Int32).new(nil))
