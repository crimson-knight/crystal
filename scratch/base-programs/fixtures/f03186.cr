require "prelude"

def foo
  v1, v2 = 1, 1
  rand(100000..10000000).times do
    v1, v2 = v2, v1 &+ v2
  end
  v2
end

ch = Channel(Int32).new

10.times do
  spawn do
    ch.send X
  end
end

X = foo

def test(ch)
  expected = X

  10.times do
    if ch.receive != expected
      return false
    end
  end

  true
end

test(ch)
