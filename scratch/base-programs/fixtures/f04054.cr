class Object; def not_nil!; self; end; end

def baz(x = 1)
  $~ = "bye"
end

baz
$~
