x = true ? Union(String | Int32) : String
if x.is_a?(String.class)
  1
else
  2
end
