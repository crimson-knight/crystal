a = 1
f = ->{
  a
  -> { a }
}
f.call.call
