macro foo
  bar
end

macro bar(file = __FILE__)
  {{file}}
end

foo
