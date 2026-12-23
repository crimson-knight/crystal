class Foo
  def initialize(value : Int32)
    @value = value
  end

  def value_ptr
    pointerof(@value)
  end
end

foo = Foo.new(10)
value_ptr = foo.value_ptr
value_ptr.value
