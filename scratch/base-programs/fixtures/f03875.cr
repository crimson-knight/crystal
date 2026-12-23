class Foo
  def initialize(@value : Int32)
  end

  def value
    @value
  end
end

foo = Foo.new(3)
Pointer(Int32 | UInt8[9]).malloc(0_u64)
foo.value
