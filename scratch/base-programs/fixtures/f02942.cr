require "prelude"
def foo
  if true
    case 0
    when 1; return 2
    else return 3
    end
  end
  4
end

foo
