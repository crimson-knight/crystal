require "prelude"
class Foo
  @@regex = /whatever/

  def self.check_regex
    @@regex == /whatever/
  end
end
Foo.check_regex
