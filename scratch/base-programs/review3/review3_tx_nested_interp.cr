def go(s)
  {% begin %}
    "#{"@[{{ "b".id }}]"}"
  {% end %}
end
p go("a@b").to_s.size > 0
