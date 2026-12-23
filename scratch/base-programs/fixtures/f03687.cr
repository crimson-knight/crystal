class Foo
  macro method_missing(call)
    {{@type.name.stringify}}
  end
end

class Bar < Foo
end

foo = Foo.new
foo.coco

bar = Bar.new
bar.coco
