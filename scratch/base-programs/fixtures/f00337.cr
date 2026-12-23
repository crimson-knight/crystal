lib LibC
  enum Foo
    A
  end
  fun my_mega_function(y : Foo) : Foo
end

LibC.my_mega_function(LibC::Foo::A)
