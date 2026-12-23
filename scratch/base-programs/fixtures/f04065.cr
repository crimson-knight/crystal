struct Tuple
  def size; {{T.size}}; end
end

def foo(x, y = 100, *args)
  x &+ y &+ args.size
end

foo 10, 20, 30, 40
