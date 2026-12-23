lib LibFoo
  union Bar
    x : ->
  end
end

a = 1

bar = LibFoo::Bar.new
bar.x = -> { a }
