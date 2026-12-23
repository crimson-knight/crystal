def foo(**args)
end

t1 = {x: 1, y: 2}
t2 = {z: 3, x: 4}
foo **t1, **t2
