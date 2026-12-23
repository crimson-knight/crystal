def foo : String?
end

def bar
  while res = foo
    yield res
  end
end

bar do |res|
  res
end
