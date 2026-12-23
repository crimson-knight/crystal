struct Tuple
  def size; {{T.size}}; end
end

def foo(x, *args)
  x &+ args.size
end

foo 10, 1, 1
