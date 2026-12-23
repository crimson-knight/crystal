def foo(&block)
  block
end

def bar
  foo do
    return
  end
end

bar
