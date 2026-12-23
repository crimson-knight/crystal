class Ex < Exception
end

a = nil
begin
rescue ex : Ex
  a = ex
end
a
