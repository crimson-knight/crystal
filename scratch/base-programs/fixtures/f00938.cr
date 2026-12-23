if true
  foo = 42
end

# Now, `@vars["foo"].type` is `Int32` and `@vars["foo"].nil_if_read?` is `true`.

begin
rescue
end

# If `@vars["foo"].nil_if_read?` is `true`, `foo` on `program.vars`
# binds to `nil` node, so `program.vars["foo"].type` becomes `Int32 | Nil`.
# However if not (it is BUG), `program.vars["foo"].type` is `Int32`
# even though the type of the node `foo` is `Int32 | Nil`.
foo
