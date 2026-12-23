module Foo(U)
  def u
    U
  end
end

struct Tuple
  include Foo(Union(*T))
end

{1, 'a'}.u
