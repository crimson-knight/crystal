require "prelude"

BAR = begin
  a = 1
  while 1 == 2
    b = 2
  end
  a
end
class Foo
  def compile
    BAR
  end
end

Foo.new.compile
