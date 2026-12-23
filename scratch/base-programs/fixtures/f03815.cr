lib LibC
  fun exit : NoReturn
end

def foo
  LibC.exit.as?(Int32)
  10
end

foo
