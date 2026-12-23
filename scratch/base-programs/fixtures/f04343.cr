__temp_1, __temp_2 = ::Channel.select({foo_select_action, bar_select_action})
case __temp_1
when 0
  body
when 1
  baz
else
  ::raise("BUG: invalid select index")
end
