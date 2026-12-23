require "prelude"

class Foo
  getter string

  def initialize(@string : String)
  end
end

def bar(&block : Foo -> _)
  block
end

block = bar do |foo|
  case foo.string
  when /foo-(.+)/
    $1
  else
    "baz"
  end
end
block.call(Foo.new("foo-bar"))
