def go(s)
  {% begin %}
    <<-TXT
      @[{{ "b".id }}]
      TXT
  {% end %}
end
p go("a@b").to_s.size > 0
