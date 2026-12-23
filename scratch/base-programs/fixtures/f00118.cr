annotation Foo; end
annotation Bar; end

class Moo
  @[Foo]
  @[Bar]
  def foo
  end
end

{% if Moo.methods.first.annotations.size == 2 %}
  1
{% else %}
  'a'
{% end %}
