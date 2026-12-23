require "prelude"

a = 1 == 1 ? Reference.new : nil
begin
  a.as(Nil)
  false
rescue ex
  ex.message.not_nil!.includes?("Cast from Reference to Nil failed") && (ex.class == TypeCastError)
end
