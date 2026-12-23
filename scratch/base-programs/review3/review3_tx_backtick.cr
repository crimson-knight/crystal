def go(s)
  {% begin %}
    `echo @[{{ "x".id }}]`
  {% end %}
end
p go("a@b").to_s.size > 0
