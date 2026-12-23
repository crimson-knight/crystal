class Foo
  def initialize(value : Int32)
    @value = value
  end

  def value
    @value
  end
end

f = Foo.new 1
f.value
