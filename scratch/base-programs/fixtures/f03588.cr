@[Flags]
enum Foo
  X
end

{{ Foo.superclass == Enum }}
