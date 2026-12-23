lib LibC
  fun foo : (->)?
end

x = LibC.foo
if x
  x.call
end
