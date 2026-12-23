class Foo
  macro method_missing(call)
    x = {{call.args[0]}}
    x
  end
end

foo = Foo.new
foo.bar(1)
