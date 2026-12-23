def foo(a : NamedTuple(a: Int32))
  1
end

def foo(a : NamedTuple(b: Int32))
  true
end

{
  foo({a: 1}),
  foo({b: 1})
}
