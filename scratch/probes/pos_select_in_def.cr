def a(v)
  select
  when v.receive
    @[Bounds(x: 1..2)]
    2
  end
end
