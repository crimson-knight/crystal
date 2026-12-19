;; Hand-written WasmGC comparison. Match render.cr's 511 fresh view objects,
;; depth-first HTML, doubling buffer and per-byte checksum on every render.
(module
  (type $view (struct (field $label i32)
                      (field $left (ref null $view)) (field $right (ref null $view))))
  (type $bytes (array (mut i8)))
  (type $builder (struct (field $data (mut (ref $bytes))) (field $size (mut i32))))
  (data $tags "<ul></ul><li></li>")

  (func $tree (param $depth i32) (param $label i32) (result (ref $view))
    (if (i32.eqz (local.get $depth))
      (then (return (struct.new $view (local.get $label) (ref.null $view) (ref.null $view)))))
    (local.set $depth (i32.sub (local.get $depth) (i32.const 1)))
    (struct.new $view (local.get $label)
      (call $tree (local.get $depth) (local.get $label))
      (call $tree (local.get $depth) (local.get $label))))

  ;; Returns the insertion offset and reserves the bytes in one step.
  (func $reserve (param $b (ref $builder)) (param $count i32) (result i32)
    (local $old (ref $bytes)) (local $next (ref $bytes)) (local $start i32) (local $end i32)
    (local.set $old (struct.get $builder $data (local.get $b)))
    (local.set $start (struct.get $builder $size (local.get $b)))
    (local.set $end (i32.add (local.get $start) (local.get $count)))
    (if (i32.gt_u (local.get $end) (array.len (local.get $old)))
      (then
        (local.set $next (array.new_default $bytes (i32.mul (array.len (local.get $old)) (i32.const 2))))
        (array.copy $bytes $bytes (local.get $next) (i32.const 0)
          (local.get $old) (i32.const 0) (local.get $start))
        (struct.set $builder $data (local.get $b) (local.get $next))))
    (struct.set $builder $size (local.get $b) (local.get $end))
    (local.get $start))

  (func $tag (param $b (ref $builder)) (param $offset i32) (param $count i32)
    (local $at i32)
    (local.set $at (call $reserve (local.get $b) (local.get $count)))
    (array.init_data $bytes $tags (struct.get $builder $data (local.get $b))
      (local.get $at) (local.get $offset) (local.get $count)))

  (func $write (param $v (ref $view)) (param $b (ref $builder))
    (local $at i32)
    (if (ref.is_null (struct.get $view $left (local.get $v)))
      (then
        (call $tag (local.get $b) (i32.const 9) (i32.const 4))
        (local.set $at (call $reserve (local.get $b) (i32.const 1)))
        (array.set $bytes (struct.get $builder $data (local.get $b)) (local.get $at)
          (struct.get $view $label (local.get $v)))
        (call $tag (local.get $b) (i32.const 13) (i32.const 5)))
      (else
        (call $tag (local.get $b) (i32.const 0) (i32.const 4))
        (call $write (ref.as_non_null (struct.get $view $left (local.get $v))) (local.get $b))
        (call $write (ref.as_non_null (struct.get $view $right (local.get $v))) (local.get $b))
        (call $tag (local.get $b) (i32.const 4) (i32.const 5)))))

  (func (export "render") (param $frame i32) (result i32)
    (local $b (ref $builder)) (local $digest i32) (local $i i32)
    (local.set $b (struct.new $builder (array.new_default $bytes (i32.const 64)) (i32.const 0)))
    (call $write (call $tree (i32.const 8)
      (i32.add (i32.const 65) (i32.rem_u (local.get $frame) (i32.const 2)))) (local.get $b))
    (loop $hash
      (local.set $digest (i32.add (local.get $digest) (i32.mul
        (array.get_u $bytes (struct.get $builder $data (local.get $b)) (local.get $i))
        (i32.add (local.get $i) (i32.const 1)))))
      (local.set $i (i32.add (local.get $i) (i32.const 1)))
      (br_if $hash (i32.lt_u (local.get $i) (struct.get $builder $size (local.get $b)))))
    (local.get $digest)))
