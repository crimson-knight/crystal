class Object; def not_nil!; self; end; end

def foo
  $? = "hey"
end

def bar
  $? = foo
  $?
end

bar
$?
