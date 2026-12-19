;; Hand-written host control. Skip the prefix and write the newline separately.
(module
  (type $bytes (array (mut i8)))
  (import "crystal_host" "write" (func $write (param i32 (ref $bytes) i32 i32)))
  (import "crystal_host" "exit" (func $exit (param i32)))
  (data $text "_hello\0a")
  (func (export "bytes_get") (param (ref $bytes) i32) (result i32)
    (array.get_u $bytes (local.get 0) (local.get 1)))
  (func (export "_start") (local $line (ref $bytes))
    (local.set $line (array.new_data $bytes $text (i32.const 0) (i32.const 7)))
    (call $write (i32.const 1) (local.get $line) (i32.const 1) (i32.const 5))
    (call $write (i32.const 1) (local.get $line) (i32.const 6) (i32.const 1))
    (call $exit (i32.const 0))
    unreachable))
