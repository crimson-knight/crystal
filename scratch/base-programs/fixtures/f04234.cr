require "prelude"

fun foo : Void
end

def bar
  case 1
  when 1
    a = 1
    foo
  when 2
    raise "oh no"
  else
  end
end

bar
1
