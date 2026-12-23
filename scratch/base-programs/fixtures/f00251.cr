class Foo
  def bar
    'a'
  end
end

def foo
  yield 1
end

a = Foo.new || nil
if a
  foo do |x|
    a.bar
  end
else
  'b'
end
