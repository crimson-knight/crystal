struct Foo::Test
  def initialize(@test : Foo::Test?)
  end
end

Foo::Test.new(Foo::Test.new(nil))
