def loop
  while true
    yield
  end
end

def once
  yield
end

loop do
  begin
    break
  ensure
    once do
      next
    end
  end
end
