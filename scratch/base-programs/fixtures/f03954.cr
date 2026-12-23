class Foo
  @f : -> Int32 = ->foo

  def self.foo
    42
  end
end

Foo.new.@f.call
