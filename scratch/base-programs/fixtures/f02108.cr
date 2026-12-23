a = ->(x : Int32) { 1 }
b = ->(x : Int32) { nil }
(a || b).call(1)
