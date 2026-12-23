class Foo
  macro bar
    {{@type.stringify}}
  end
end

Foo.bar
