class Foo
  A = begin
    return if 1 == 2
  end
end

Foo::A
