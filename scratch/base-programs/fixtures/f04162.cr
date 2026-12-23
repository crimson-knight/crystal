require "prelude"

t = {1} || 2 || {true}
t = {1} || 2
t.as(Tuple)[0]
