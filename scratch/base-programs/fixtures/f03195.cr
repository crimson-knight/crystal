require "prelude"

int = 3
case int
when 0
    puts 0
when 1, 2, Int32
    puts "1 | 2 | Int32"
else
    puts int
end
