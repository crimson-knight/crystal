require "prelude"

private record Foo,
  proc : String ->

def bar(&proc : String ->)
  baz(&proc)
end

def baz(&proc : String ->)
end

([] of Foo).each do |foo|
  bar(&foo.proc)
end

1
