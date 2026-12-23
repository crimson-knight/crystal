def foo
  yield
end

var = 1
begin
  foo do
    var = "foo"
  end
rescue
end
var
