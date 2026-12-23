struct Proc
  def t
    {{ T.class_name }}
  end
end

->(x : Int32) { 'a' }.t
