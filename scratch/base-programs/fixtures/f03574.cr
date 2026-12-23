class Foo(T)
  def foo
    {{ @type.type_vars.first.is_a?(NumberLiteral) }}
  end
end
Foo(1).new.foo
