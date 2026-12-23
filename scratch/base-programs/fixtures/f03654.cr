require "prelude"

macro expand
  {{ yield }}
end

def foo
  {:foo => 1}
end

expand do
  x = foo[:foo] += 1
  puts x
end
