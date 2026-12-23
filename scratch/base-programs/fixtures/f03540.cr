a = 0
{% for i in [1, 2, 3] %}
  a &+= {{i}}
{% end %}
a
