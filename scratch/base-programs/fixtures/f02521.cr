class Gen(T)
end

foo = 42
if foo.is_a?(String)
  Gen(typeof(foo) | Int32)
else
  'a'
end
