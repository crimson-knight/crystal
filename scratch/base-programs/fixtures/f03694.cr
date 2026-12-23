class Foo
  macro method_missing(call)
    {{call.args.join(" &+ ").id}}
  end
end

Foo.new.foo(1, 2, 3)
