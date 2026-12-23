class Foo
  def bar
    true
  end
end

foo = Foo.new || nil
if 1 == 1 && foo.is_a?(Foo) && foo.bar
  1
else
  2
end
