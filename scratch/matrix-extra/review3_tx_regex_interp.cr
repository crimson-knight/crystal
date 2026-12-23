def go(s)
  {% begin %}
    c = "b"
    s =~ /@[#{c}]/
    1
  {% end %}
end
p go("a@b").to_s.size > 0
