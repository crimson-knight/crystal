require "prelude"

x = true ? {1, "", 3} : {4, 5}
a, b = x
{a, b}
