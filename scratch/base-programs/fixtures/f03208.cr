def raise(exception)
  x = uninitialized NoReturn
  x
end

lib LibFoo
  $foo : ->
end

LibFoo.foo = ->{ }
