class Foo(T, K)
  def self.foo : String
    {{ @type.type_vars.map(&.stringify).join("-") }}
  end
end
Foo.foo
