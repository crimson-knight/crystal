while true
  begin
    foo = 1
    break
  rescue
    foo
    break
  end

  foo &+ 2
end
