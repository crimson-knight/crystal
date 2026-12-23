macro some_macro(a=5, *args)
  {{a.stringify}}
end

some_macro 1, 2, 3, 4
