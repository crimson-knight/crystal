def go(s)
  {% begin %}
    s =~ /@[A]/
    1
  {% end %}
end
p go("a@b").to_s.size > 0
