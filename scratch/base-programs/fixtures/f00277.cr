lib Fake
  fun foo(func : -> Void)
end

def foo(&block : -> Void)
  Fake.foo block
end

foo do
  1
end
