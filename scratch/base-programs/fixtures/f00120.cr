annotation Foo; end
annotation Bar; end

class Moo
  def foo(@[Foo] @[Bar] value)
  end
end

{% if Moo.methods.first.args.first.annotations.size == 2 %}
  1
{% else %}
  'a'
{% end %}
