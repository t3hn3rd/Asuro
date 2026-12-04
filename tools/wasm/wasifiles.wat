(module
  (import "wasi_snapshot_preview1" "fd_prestat_get"
    (func $prestat (param i32 i32) (result i32)))
  (import "wasi_snapshot_preview1" "path_open"
    (func $open (param i32 i32 i32 i32 i32 i64 i64 i32 i32) (result i32)))
  (import "wasi_snapshot_preview1" "fd_read"
    (func $read (param i32 i32 i32 i32) (result i32)))
  (import "wasi_snapshot_preview1" "fd_write"
    (func $write (param i32 i32 i32 i32) (result i32)))
  (import "wasi_snapshot_preview1" "fd_close"
    (func $close (param i32) (result i32)))
  (import "wasi_snapshot_preview1" "proc_exit"
    (func $exit (param i32)))

  (memory (export "memory") 1)
  (data (i32.const 64) "in.txtout.txthelloworld")

  (func $check (param $errno i32)
    (if (local.get $errno)
      (then (call $exit (local.get $errno)))))

  (func (export "_start")
    (local $fd i32)
    (local $count i32)

    ;; Asuro supplies the application home at preopen fd 3.
    (call $check (call $prestat (i32.const 3) (i32.const 24)))

    ;; Open in.txt relative to that preopen with FD_READ (bit 1).
    (call $check
      (call $open (i32.const 3) (i32.const 0) (i32.const 64) (i32.const 6)
        (i32.const 0) (i64.const 2) (i64.const 0) (i32.const 0) (i32.const 0)))
    (local.set $fd (i32.load (i32.const 0)))

    ;; Stream the input in 4 KiB chunks so the guest can read larger files.
    (i32.store (i32.const 8) (i32.const 4096))
    (block $eof
      (loop $next
        (i32.store (i32.const 12) (i32.const 4096))
        (call $check (call $read (local.get $fd) (i32.const 8) (i32.const 1) (i32.const 16)))
        (local.set $count (i32.load (i32.const 16)))
        (br_if $eof (i32.eqz (local.get $count)))
        (i32.store (i32.const 12) (local.get $count))
        (call $check (call $write (i32.const 1) (i32.const 8) (i32.const 1) (i32.const 16)))
        (if (i32.ne (i32.load (i32.const 16)) (local.get $count))
          (then (call $exit (i32.const 29))))
        (br $next)))
    (call $check (call $close (local.get $fd)))

    ;; Open or create out.txt with FD_WRITE (bit 6).
    (call $check
      (call $open (i32.const 3) (i32.const 0) (i32.const 70) (i32.const 7)
        (i32.const 1) (i64.const 64) (i64.const 0) (i32.const 0) (i32.const 0)))
    (local.set $fd (i32.load (i32.const 0)))
    (i32.store (i32.const 8) (i32.const 77))
    (i32.store (i32.const 12) (i32.const 10))
    (call $check (call $write (local.get $fd) (i32.const 8) (i32.const 1) (i32.const 16)))
    (if (i32.ne (i32.load (i32.const 16)) (i32.const 10))
      (then (call $exit (i32.const 29))))
    (call $check (call $close (local.get $fd)))))
