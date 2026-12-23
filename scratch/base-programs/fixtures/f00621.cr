def capture(&block)
  block
end

def loop
  while 1 == 1
    yield
  end
end

x = 1
loop do
  x = 1 == 2 ? 1 : nil
  if x
    capture do
      x &+ 1
    end
  end
end
