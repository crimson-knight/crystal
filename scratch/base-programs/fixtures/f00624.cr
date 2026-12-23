def capture(&block)
  block
end

def loop(&block)
  yield
end

loop do
  x = 1 == 2 ? 1 : nil
  x = 1 == 2 ? 1 : nil
  if x
    capture do
      x &+ 1
    end
  end
end
