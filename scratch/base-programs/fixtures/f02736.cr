require "prelude"

alias Alias = Nil | Array(Alias)

a = [] of Alias
b = a.map(&.to_s).join
