annotation Foo
end

class Moo
  def foo
  end
end

{% if Moo.methods.first.annotation(Foo) %}
  1
{% else %}
  'a'
{% end %}
