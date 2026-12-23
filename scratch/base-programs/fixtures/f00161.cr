annotation Foo
end

annotation Bar
end

class Moo
  @[Bar]
  def foo
  end
end

{% if Moo.methods.first.annotation(Foo) %}
  1
{% else %}
  'a'
{% end %}
