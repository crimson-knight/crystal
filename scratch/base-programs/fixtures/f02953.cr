require "prelude"

a = 1 || 1.5 || 'a'
begin
  a.as(Float64 | Char)
  false
rescue ex
  ex.message.not_nil!.includes?("Cast from Int32 to (Char | Float64) failed") && (ex.class == TypeCastError)
end
