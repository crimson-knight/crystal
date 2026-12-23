class A
end

{% if true %}
  class C; end
  {% skip_file %}
  class D; end
{% end %}

class B
end
