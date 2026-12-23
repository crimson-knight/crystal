class Foo
  macro method_missing(call)
    "{{@type.name.id}}{{call.name.id}}"
  end
end

class Bar < Foo
end

foo = Bar.new || Foo.new
foo.coco
