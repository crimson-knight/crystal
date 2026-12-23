class Foo
  @@foo = 1
  f = -> { @@foo }
end
f.call
