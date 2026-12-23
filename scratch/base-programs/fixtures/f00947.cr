def loop
  while true
    yield
  end
end

loop do
  begin
    break
  ensure
    next
  end
end
