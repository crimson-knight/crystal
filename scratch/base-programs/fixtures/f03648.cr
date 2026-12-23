macro foo
  {{ yield }}
  __LINE__
end

foo do
  1
end
