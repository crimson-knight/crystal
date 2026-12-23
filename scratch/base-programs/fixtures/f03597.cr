macro foo(*elems)
  {% for elem, i in elems %}
    %var{elem, i} = {{elem}}
  {% end %}

  %total = 0
  {% for elem, i in elems %}
    %total &+= %var{elem, i}
  {% end %}
  %total
end

z = foo 4, 5, 6
z
