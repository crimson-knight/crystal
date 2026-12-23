macro a(b)
  {{yield b}}
end

a("foo") do |c|
  {{c}}
end
