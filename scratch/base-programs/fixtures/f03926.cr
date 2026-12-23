lib LibFoo
  enum MyEnum : UInt16
    X = 1
  end
end

->(x : LibFoo::MyEnum) {
  x
}.call(LibFoo::MyEnum::X)
