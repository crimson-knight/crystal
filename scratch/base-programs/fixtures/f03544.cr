def bar_baz
  1
end

def foo : Int32
  {% begin %}
    bar_{{ "baz".id }}
  {% end %}
end

foo
