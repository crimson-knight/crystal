class Foo(T)
  def self.foo
    {% begin %}
      {{ Array(T) }}
    {% end %}
  end
end

Foo(Int32).foo
