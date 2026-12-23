annotation Foo; end
annotation Bar; end

class Moo
  def foo(@[Foo] @[Bar] value)
  end
end

{% if Moo.methods.first.args.first.annotations(Foo).size == 1 %}
  1
{% else %}
  'a'
{% end %}
