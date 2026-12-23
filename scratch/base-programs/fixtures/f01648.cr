macro id(x)
  {{x}}
end

begin
rescue ex
  id(ex)
end

1
