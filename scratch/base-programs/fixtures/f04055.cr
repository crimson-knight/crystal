class Object; def not_nil!; self; end; end

def bar(x = 0)
  $~ = "yes"
end

macro foo
  bar
  $~
end

foo
