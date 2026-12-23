enum Foo
  macro bar
    10 + 20
  end

  A = bar
end

Foo::A.value
