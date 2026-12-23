struct Tuple
  def foo(x : U) forall U
    {{T.size}}
  end
end

{1, 3}.foo(1)
