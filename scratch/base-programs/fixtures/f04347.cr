__temp_1, __temp_2 = ::Channel.select({foo_select_action!})
case __temp_1
when 0
  x = __temp_2.as(typeof(foo!))
  x + 1
else
  ::raise("BUG: invalid select index")
end
