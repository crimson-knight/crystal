require "bool"

def foo(key, default)
  foo(key) { default }
end

def foo(key)
  if !(true)
    return yield key
  end
  yield key
end

foo(1, nil)
