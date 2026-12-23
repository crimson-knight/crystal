class Foo
  @x = 1
end

def bug
  ->{
    Foo.new.@x
  }
end

bug
