def yielder(&block : Int32 -> U) forall U
  yield 1
  U
end

yielder { next 'a' if true; 1 }
