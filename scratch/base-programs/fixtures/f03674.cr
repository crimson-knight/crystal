macro foo(line = __END_LINE__)
  {{line}}
end

foo do
  1
end
