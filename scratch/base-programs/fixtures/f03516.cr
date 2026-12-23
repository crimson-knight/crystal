require "prelude"

lib LibC
  $x : ->
end

LibC.x = ->{}
LibC.x.call
