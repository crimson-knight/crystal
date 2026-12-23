require "prelude"
a = [1] || [1.1]
a.tap { |x| x }
