def foo
  {% for i in 0 .. 2 %}
    yield {{i}}
  {% end %}
end

a = 0
foo do |x|
  a &+= x
end
a
