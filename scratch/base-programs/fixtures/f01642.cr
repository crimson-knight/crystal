module Foo(T)
  def self.foo(foo : U) forall U
    { {{ T }}, {{ U }} }
  end
end

Foo(Int32).foo("foo")
