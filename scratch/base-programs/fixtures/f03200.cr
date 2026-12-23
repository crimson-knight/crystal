def foo(&block : Int32 ->)
  block.call(1)
end

class Foo
  def bar
    foo do
      self
    end
  end
end

Foo.new.bar
