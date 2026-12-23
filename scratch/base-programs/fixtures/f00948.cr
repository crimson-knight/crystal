while true
  begin
    break
  ensure
    a = 0
    while a < 1
      a = 1
      next
    end
  end
end
