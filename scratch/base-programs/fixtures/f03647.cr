macro foo
  {{ yield }}
  __LINE__
end

foo
