annotation Foo
end

class Moo
  def foo
  end
end

{% unless Moo.methods.first.annotations(Foo).empty? %}
  1
{% else %}
  'a'
{% end %}
