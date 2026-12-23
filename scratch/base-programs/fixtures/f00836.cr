  require "macros"
  require "object/properties"

  record Foo,
    # This is a multiline
    # comment
    name : String?,
    # This is a single line comment
    val = 1

  Foo.new("test").name
  Foo.new("test").val
