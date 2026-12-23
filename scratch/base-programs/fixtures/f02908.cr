lib LibFoo
  enum Bar
    A = 1
    B = A + 1
    C = B + 1
  end
end

LibFoo::Bar::C
