enum Foo
  {% for name in %w(A B C) %}
    {{name.id}}
  {% end %}
end

Foo::A
