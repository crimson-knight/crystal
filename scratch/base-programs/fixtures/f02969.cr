class Foo
end
a = 1 == 1 ? Reference.new : (1 == 2 ? Foo.new : nil)
a.as(Void*).address
