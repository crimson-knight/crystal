struct Tuple
  def size; {{T.size}}; end
end

def foo(x = 100, *args)
  x &+ args.size
end

foo
