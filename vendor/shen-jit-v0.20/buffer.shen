\\ Checked byte views over managed bytes or a sized pointer. No FFI library is needed.
\\ A view borrows the exact storage object; it never copies a pointer or releases storage.
\\ Closing that original pointer makes subsequent view operations raise. Independently
\\ copied pointers and closing storage during a native call remain the caller's responsibility.
\\ The module loads the typed view operations and builder after their schemas.

(shen.x.namespace buffer
  (use shen-jit)
  (use option)
  (import struct defstruct)
  (shadow index length)
  (export append! append-byte! append-string! builder builder-length bytes copy-into!
    buffer.cursor => cursor equal? finish from-string make new slice storage buffer.string => string wrap)

\\ A view's start is not negative and not past its end, so that its length is not negative, which the
\\ accessors' one unsigned comparison relies on; that its storage reaches the end, check tests.
(define make
  Storage Start End -> (view.make Storage Start End)
      where (and (shen-jit.fixnum? Start) (shen-jit.fixnum? End) (<= 0 Start) (<= Start End))
  _ Start End -> (error "buffer: ~S to ~S is no range of a view" Start End))

\\ check gives back a view it finds whole, and what it found holds while a loop that calls nothing and
\\ kills no pointer runs: a typed loop over one view checks it once.
(shen-jit.guard check)

(defstruct builder
  (limit : fixnum)
  (mutable storage : (option.t view))
  (mutable length : fixnum))

(preclude [builder.%match])

)
