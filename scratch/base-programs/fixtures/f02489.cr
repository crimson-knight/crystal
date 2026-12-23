class Foo(T)
end

class Bar
  @@x = uninitialized Foo
end

Bar.new
