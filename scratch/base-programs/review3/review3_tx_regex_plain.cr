def go(s)
  {% begin %}
    s =~ /[^@]+@[^@]+/
    1
  {% end %}
end
p go("a@b").to_s.size > 0
