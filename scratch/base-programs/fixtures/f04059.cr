struct Tuple
  def size; {{T.size}}; end
end

def foo(*args)
  args.size
end

foo 1, 1, 1
