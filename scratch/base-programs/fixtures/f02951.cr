require "prelude"

a = 1 || 'a'
begin
  a.as(Char)
  false
rescue ex
  ex.message.not_nil!.includes?("Cast from Int32 to Char failed") && (ex.class == TypeCastError)
end
