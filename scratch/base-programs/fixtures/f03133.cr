def foo
  yield 4
end

a = 1
->{
  b = 2
  ->{
    -> {
      -> {
        c = 3
        foo do |d|
          -> {
            a &+ b &+ c &+ d
          }
        end
      }
    }
  }
}.call.call.call.call.call
