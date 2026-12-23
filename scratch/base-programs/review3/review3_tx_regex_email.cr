def go(s)
  {% begin %}
    s =~ /\A[\w+.]+@[\w.]+\z/
    1
  {% end %}
end
p go("a@b").to_s.size > 0
