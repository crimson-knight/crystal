macro foo(*elems)
  {% for elem, i in elems %}
    %var{i} = {{elem}}
  {% end %}

  %total = 0
  {% for elem, i in elems %}
    %total &+= %var{i}
  {% end %}
  %total
end

z = 0
z &+= foo 4, 5, 6
z &+= foo 40, 50, 60
z
