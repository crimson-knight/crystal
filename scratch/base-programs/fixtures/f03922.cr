class Foo
  def self.bla
    1
  end
end

f = ->Foo.bla
f.call
