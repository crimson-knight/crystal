def foo
end

def bar(&block)
  yield
  1
end

bar &->foo
