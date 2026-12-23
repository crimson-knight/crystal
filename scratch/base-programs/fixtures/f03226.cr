class Foo
  @next : Foo?

  def next=(n)
    @next = n
  end

  def next
    @next
  end
end

a = Foo.allocate
a.next = Foo.allocate
a = a.next
