lib Test
  type K = Void*
  fun foo : K
end

Test.foo + 1
Test.foo - Test.foo
Test.foo.realloc(1)
