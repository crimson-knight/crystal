class Hash(K, V)
end

def foo(x : K, y : V) forall K, V
  {} of K => V
end

x = foo 1, 'a'
y = foo 'a', 1
x
