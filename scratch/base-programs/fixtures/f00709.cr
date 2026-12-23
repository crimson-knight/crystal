def foo(x : {X, Y}) forall X, Y
  1
end

def foo(x : {X, Y, Z}) forall X, Y, Z
  'a'
end

x = {1, 2} || {1, 2, 3}
foo x
