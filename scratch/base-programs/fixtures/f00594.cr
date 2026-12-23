lib LibC
  fun foo(callback : ->)
end

a = 1
LibC.foo(-> { a })
