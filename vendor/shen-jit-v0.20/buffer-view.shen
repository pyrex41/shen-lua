\\ A view: the original owner, start and exclusive end. Metadata is not mutated. Read first, under
\\ (tc -), so that buffer-typed.shen can type its checks over the struct, and buffer.shen call them.

(shen.x.namespace buffer
  (use shen-jit)
  (import struct defstruct)
  (externals [wof wu<])
  (export view view? view.end view.owner view.start)

(define show-view
  V -> (make-string "#<view ~A..~A>" (view.start V) (view.end V)))

(defstruct view
  (printer show-view)
  (owner : storage)
  (start : fixnum)
  (end : fixnum))

\\ Whether 0 <= I < N, for an N that is not negative: I below N as unsigned 64-bit words, as a negative I
\\ is above any such N, which typed code compares in one instruction and other code without making them.
(define below?
  I N -> (shen-jit.word-op wu< (shen-jit.word-op wof I 0) (shen-jit.word-op wof N 0)))

(declare below? [fixnum --> [fixnum --> boolean]])

\\ A string as a copy's source, which the byte primitives read as they read bytes, for append-string!:
\\ never a view's storage, as a view may be written.
(define text-source
  Text -> Text)

(declare text-source [string --> storage])

\\ Additional native signatures for checked view operations.
(declare shen-jit.pointer? [A --> boolean])
(declare shen-jit.pointer-address [storage --> number])
(declare shen-jit.string->bytes [string --> storage])
(declare shen-jit.bytes->string [storage --> [fixnum --> [fixnum --> string]]])
(declare shen-jit.copy-bytes [storage --> [fixnum --> [storage --> [fixnum --> [fixnum --> storage]]]]])
(declare shen-jit.xxh64 [storage --> [storage --> [fixnum --> [fixnum --> [fixnum --> storage]]]]])

)
