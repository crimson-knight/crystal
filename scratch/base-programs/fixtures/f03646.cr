macro foo
  bar
end

macro bar(line = __LINE__)
  {{line}}
end

foo
