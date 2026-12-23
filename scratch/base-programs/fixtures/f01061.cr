class Parent(T)
end

class Child < Parent(Int32)
end

class Foo(T)
end

class Bar(T)
  @foo = Foo(Parent(T).class).new
end

Bar(Int32).new.@foo
