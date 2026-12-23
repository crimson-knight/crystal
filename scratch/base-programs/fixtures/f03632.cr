class Foo
  {% begin %}
    @x = 1
  {% end %}
end

Foo.new.@x
