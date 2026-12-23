annotation Foo
end

annotation Bar
end

class Moo
  @[Bar]
  def foo
  end
end

{% unless Moo.methods.first.annotations(Foo).empty? %}
  1
{% else %}
  'a'
{% end %}
