def yielder(&block : -> U) forall U
  yield
  U
end

yielder { 1 }
