lib LibFoo
  @[Raises]
  fun some_fun : Int32
end

def foo
  LibFoo.some_fun
end

foo
