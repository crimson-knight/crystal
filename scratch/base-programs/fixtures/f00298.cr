def foo(&block)
  block
end

def bar
  foo do
    break
  end
end

bar
