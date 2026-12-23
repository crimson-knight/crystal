require "prelude"
CONST = (raise "OH NO" if 1 == 2)

def doit
  CONST
rescue
end

doit.nil?
