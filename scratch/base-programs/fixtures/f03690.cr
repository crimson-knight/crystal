module Moo
  macro method_missing(call)
    {{@type.name.stringify}}
  end
end

class Foo
  include Moo
end

Foo.new.coco
