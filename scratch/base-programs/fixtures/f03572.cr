class Foo(T)
  def foo
    {{ @type.type_vars.first.name.stringify }}
  end
end
Foo(Int32).new.foo
