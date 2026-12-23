class Foo
  @[Deprecated("Do not use me")]
  def m
  end
end

def twice
  yield
  yield
end

twice { Foo.new.m }
