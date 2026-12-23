def foo(&block : Int32 -> U) forall U
  block
end

a = 1
g = foo { |x| x &+ a }
h = foo { |x| x.to_f + a }
(g.call(3) + h.call(5)).to_i!
