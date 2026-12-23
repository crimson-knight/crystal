lib LibFoo
  union Bar
    x : Int32
  end
end

bar = LibFoo::Bar.new
bar.x = 10
x = bar || nil
if x
  x.x
else
  1
end
