class Foo
  macro method_missing(call)
    {% call.raise "missing bar" %}
  end
end

Foo.new.bar
