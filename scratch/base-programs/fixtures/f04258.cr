struct Foo
  def bar; end
end

def foo
  with Foo.new yield
  1
end

foo { bar }
