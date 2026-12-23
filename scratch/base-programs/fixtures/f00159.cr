annotation Foo
end

class Moo
  @[Foo]
  def foo
  end
end

{% if Moo.methods.first.annotation(Foo) %}
  1
{% else %}
  'a'
{% end %}
