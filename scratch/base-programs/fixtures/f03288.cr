macro bar
  10 + 20
end

enum Foo
  A = bar
end

Foo::A.value
