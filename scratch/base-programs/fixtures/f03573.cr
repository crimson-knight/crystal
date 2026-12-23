module Foo(T)
  def self.foo
    {{ @type.type_vars.first.name.stringify }}
  end
end
Foo(Int32).foo
