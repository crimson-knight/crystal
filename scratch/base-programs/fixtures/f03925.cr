lib LibFoo
  enum MyEnum
    X = 1
  end
end

->(x : LibFoo::MyEnum) {
  x
}.call(LibFoo::MyEnum::X)
