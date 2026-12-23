class Foo
  def initialize(@ivar : Int32)
    meth
  end

  def meth
    r = self.class.new(5)
    r.@ivar
  end
end

Foo.new(6)
