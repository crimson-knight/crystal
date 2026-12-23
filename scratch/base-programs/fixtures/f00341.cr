lib LibFoo
  struct Bar
    x : -> Int32
  end
end

a = 1

bar = LibFoo::Bar.new
bar.x = -> { a }
