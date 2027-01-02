# crystal: strict
# Narrows a mixed value, keeping a negative payload intact.
def display(value : Int32 | String | Nil) : Nil
  if value.is_a?(Int32)
    puts value + 1
  elsif value.is_a?(String)
    puts value
  else
    puts "missing"
  end
end

display(-42)
display("text")
display(nil)
