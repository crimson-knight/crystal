class Foo
  def initialize(x : Int32)
  end
end

a = 1 > 0 ? nil : 1
Foo.new(a)
