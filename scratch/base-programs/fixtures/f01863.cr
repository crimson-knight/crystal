lib LibC
  fun exit : NoReturn
end

def foo(x : Int32)
  'a'
end

x = 1
LibC.exit if x.is_a?(Int32)

foo(x: x)
