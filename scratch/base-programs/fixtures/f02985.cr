class Foo
  def next=(@next : Foo)
  end
end

f = Foo.new
f.next = f
