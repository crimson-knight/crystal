__temp_1, __temp_2 = ::Channel.non_blocking_select({foo_select_action})
case __temp_1
when 0
  body
else
  baz
end
