def go(s)
  {% begin %}
    s =~ /@[{{ "b".id }}]/
    1
  {% end %}
end
p go("a@b").to_s.size > 0
