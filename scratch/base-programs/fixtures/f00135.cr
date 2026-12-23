annotation Foo
end

class Moo
  @[Foo]
  @[Foo]
  def foo
  end
end

{% if Moo.methods.first.annotations(Foo).size == 2 %}
  1
{% else %}
  'a'
{% end %}
