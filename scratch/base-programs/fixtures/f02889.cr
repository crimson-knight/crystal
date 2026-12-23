def fn(x : Int32, &block)
  x
end

def fn(x : Char, &block : -> Int32)
  block.call
end

a = fn(1 || 'a') { 2 }
b = fn('a' || 1) { 2 }
a &+ b
