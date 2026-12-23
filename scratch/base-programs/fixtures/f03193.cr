@[Extern(union: true)]
struct Foo
  @a = uninitialized Int32
  @b = uninitialized Int16
  @c = uninitialized Int8
end

x = Foo.new
