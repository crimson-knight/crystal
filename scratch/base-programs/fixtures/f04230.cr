require "prelude"

abstract class Foo
end

class Bar < Foo
  def foo
    123
  end
end

begin
  (Foo || Bar).new
  ""
rescue ex
  ex.message.not_nil!
end
