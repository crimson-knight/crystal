lib LibFoo
  X = 10
  enum Bar
    A = X
    B = A + 1
    C = B + 1
  end
end

LibFoo::Bar::C
