class Foo(T)
  macro foo
    {{T}}
  end
end

alias FooInt32 = Foo(Int32)

class Bar
  def self.foo
    FooInt32.foo
  end
end

Bar.foo
