struct Int32
  FOO = 'a'
end

def foo(x : U) forall U
  U::FOO
end

foo 1
