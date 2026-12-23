lib LibFoo
  fun foo
end

{% if LibFoo.methods.size == 1 %}
  true
{% else %}
  1
{% end %}
