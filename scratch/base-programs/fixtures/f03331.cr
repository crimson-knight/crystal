require "prelude"

class Foo
  def initialize
    exit if 1 == 2
  end
end

begin
  begin
    while true
    end
  ensure
    Foo.new.object_id
  end
ensure
end
