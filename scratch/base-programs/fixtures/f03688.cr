module Moo
  def lala
    1
  end
end

class Foo
  include Moo

  macro method_missing(call)
    2
  end
end

Foo.new.lala
