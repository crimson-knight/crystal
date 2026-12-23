a = 1
f = -> { a }
a = 2.5
f.call.to_i!
