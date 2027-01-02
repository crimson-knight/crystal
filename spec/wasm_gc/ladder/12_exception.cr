# crystal: strict
# Exercises cleanup after a normal return and a caught exception.
def render(should_raise : Bool) : Nil
  raise "missing view" if should_raise
  puts "rendered"
rescue error : Exception
  puts error.message
ensure
  puts "cleanup"
end

render(false)
render(true)
