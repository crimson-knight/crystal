abstract class AppError < Exception
end
@[Bounds(x: {1..2, AppError})]
def read(x : Int32)
  x
end
puts read(1)
