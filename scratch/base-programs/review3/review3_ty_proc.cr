struct Later2
end
f = ->(x : Array(Later2), y : Later2 | Nil) : Array(Later2) { x }
p f.call([Later2.new], nil).size
