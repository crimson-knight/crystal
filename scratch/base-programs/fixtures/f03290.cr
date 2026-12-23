@[Flags]
enum Foo
  A
  B
end

x = 0
x &+= 1 if Foo::None.none?
x &+= 2 if Foo::A.none?
x
