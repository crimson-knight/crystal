def do_something(value : Int32)
  value + 1
  1.5
end

def do_something(value : Char)
  value.ord
  false
end

do_something value: 7.as(Int32 | Char)
