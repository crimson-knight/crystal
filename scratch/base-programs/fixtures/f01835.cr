struct Tuple
  def self.new(*args)
    args
  end
end

macro foo(x)
  {{ x }}
end

a, *b, c = 1, 2, 3, 4, 5
foo(b)
