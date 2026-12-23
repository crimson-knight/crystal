require "prelude"

def foo
  yield 1
end

ary = [foo { |x| x.abs }]
ary[0]
