at_exit { STDOUT.puts "at_exit ran" }

def fail_deep : Nil
  raise ArgumentError.new("unhandled probe")
end

fail_deep
