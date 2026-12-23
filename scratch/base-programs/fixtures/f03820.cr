require "prelude"

lib LibC
  fun exit2 : NoReturn
end

if (a = LibC.exit2) && a.size == 3
end
