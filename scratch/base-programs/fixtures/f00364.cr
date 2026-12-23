lib Lib
  struct X
    x : Int32
  end

  type Y = X
  fun foo : Y
end

Lib.foo.@x
