@[Flags]
enum Foo
  A = 1 << 30
  B = 1 << 31
end

Foo::All.value
