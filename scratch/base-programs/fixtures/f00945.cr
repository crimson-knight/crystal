def loop
  while true
    yield
  end
end

loop do
  begin
    break
  ensure
    loop do
      break
    end
  end
end
