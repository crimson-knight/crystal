macro foo
  bar
end

macro bar(dir = __DIR__)
  {{dir}}
end

foo
