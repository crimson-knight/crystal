class User
  annotation Foo
  end
  {% if false %}
  def a
  end
  {% end %}
  @[Foo]
  {% if false %}
  def b
  end
  {% end %}
end
p 1
