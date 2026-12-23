class Foo
  def bar
    1
  end
end

f = nil || Foo.new
f ? f.bar : 10
