require "prelude"

alias Alias = Array(Alias)

a = [] of Alias
b = a.map(&.to_s).join
