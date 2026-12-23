module Moo
  def foo(@foo : Int32)
  end
end

class Object
  include Moo
end
