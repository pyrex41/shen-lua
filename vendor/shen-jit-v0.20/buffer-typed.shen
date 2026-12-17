\\ The checks every access to a view makes, and the accessors over them, typed: read under (tc +),
\\ after buffer-view.shen, which declares the view struct, and before buffer.shen, which calls them. A
\\ typed program inlines them and keeps a view's offsets in registers, as it reads the struct's fixnum
\\ fields into them; untyped code calls them as before, with the same checks and the same errors.

(shen.x.namespace buffer
  (use shen-jit)
  (shadow index length)
  (export check end index length new offset offset-at owner range u8 u8-> u16-be u16-be-> u32-be u32-be->
          u16-le u16-le-> u32-le u32-le-> s32-be s32-be-> s32-le s32-le-> f64-le f64-le-> wrap)

\\ An index: a fixnum that is not negative. The bit operation raises for a number that is not one.
(define index
  {fixnum --> fixnum}
  N -> (let I (shen-jit.bit-or N 0)
         (if (fx>= I 0) I (error "buffer: ~S is not a nonnegative index" N))))

(define range
  {fixnum --> fixnum --> fixnum --> fixnum}
  Length Start Count ->
    (let I (index Start) N (index Count)
      (if (and (fx<= I Length) (fx<= N (fx- Length I)))
          I
          (error "buffer: range ~A + ~A exceeds ~A bytes" I N Length))))

\\ The byte primitives read strings too, but a buffer's storage is bytes it may write, or a pointer.
(define storage-length
  {storage --> fixnum}
  Storage -> (if (string? Storage)
                 (error "bytes: ~S is not a byte buffer" Storage)
                 (if (and (shen-jit.pointer? Storage) (= (shen-jit.pointer-address Storage) 0))
                     (error "buffer: storage is closed")
                     (shen-jit.bytes-length Storage))))

\\ storage-length's tests, made here rather than called: a typed program inlines check into the loop
\\ that reads a view, and a call there whose value the loop uses would take its registers away. An
\\ error, which leaves, does not.
(define check
  {view --> view}
  V -> (if (view? V)
           (let Storage (view.owner V)
             (if (string? Storage)
                 (error "bytes: ~S is not a byte buffer" Storage)
                 (if (and (shen-jit.pointer? Storage) (= (shen-jit.pointer-address Storage) 0))
                     (error "buffer: storage is closed")
                     (if (fx<= (view.end V) (shen-jit.bytes-length Storage))
                         V
                         (error "buffer: backing storage is shorter than the view")))))
           (error "buffer: ~S is not a view" V)))

\\ The length of a view already checked, and a byte written at I within it, for a builder, whose storage
\\ is a view it made and keeps to itself. length and u8-> do the same once they have tested, written out:
\\ through these, a call of either took 5 to 11% longer.
(define unchecked-length
  {view --> fixnum}
  Checked -> (fx- (view.end Checked) (view.start Checked)))

(define unchecked-u8->
  {view --> fixnum --> fixnum --> view}
  Checked I Byte -> (do (shen-jit.u8! (view.owner Checked) (fx+ (view.start Checked) I) Byte) Checked))

(define owner
  {view --> storage}
  V -> (view.owner (check V)))

(define offset
  {view --> fixnum}
  V -> (view.start (check V)))

(define end
  {view --> fixnum}
  V -> (view.end (check V)))

(define length
  {view --> fixnum}
  V -> (let Checked (check V) (fx- (view.end Checked) (view.start Checked))))

\\ A byte read or written at I: range's tests for one byte, made here for the same reason. A view's
\\ length is not negative, as make, wrap and slice see to, so one unsigned comparison tests both ends;
\\ only where it fails is it told which.
(define u8
  {view --> fixnum --> fixnum}
  V I -> (let Checked (check V)
              Start (view.start Checked)
              Length (fx- (view.end Checked) Start)
           (if (below? I Length)
               (shen-jit.u8 (view.owner Checked) (fx+ Start I))
               (outside I 1 Length))))

(define u8->
  {view --> fixnum --> fixnum --> view}
  V I Byte -> (let Checked (check V)
                   Start (view.start Checked)
                   Length (fx- (view.end Checked) Start)
                (if (below? I Length)
                    (do (shen-jit.u8! (view.owner Checked) (fx+ Start I) Byte) V)
                    (outside I 1 Length))))

\\ The error of N bytes at I that are not all within Length.
(define outside
  {fixnum --> fixnum --> fixnum --> A}
  I N Length -> (if (fx< I 0)
                    (error "buffer: ~S is not a nonnegative index" I)
                    (error "buffer: range ~A + ~A exceeds ~A bytes" I N Length)))

\\ Where a field of Width bytes at I starts in the storage: range's tests for a width that is not
\\ negative, made here as u8 makes them, so that an accessor's code calls nothing: 0 <= I <= Length -
\\ Width as one unsigned comparison, once Width fits at all.
(define field-offset
  {view --> fixnum --> fixnum --> fixnum}
  Checked I Width ->
    (let Start (view.start Checked)
         Length (fx- (view.end Checked) Start)
      (if (and (fx<= Width Length) (below? I (fx- Length (fx- Width 1))))
          (fx+ Start I)
          (outside I Width Length))))

\\ Where N bytes at I of V start in V's storage, V and the range checked, for a caller that writes
\\ them there itself, as write-layout does, with one check for all its stores.
(define offset-at
  {view --> fixnum --> fixnum --> fixnum}
  V I N -> (field-offset (check V) I N))

(define swap16
  {fixnum --> fixnum}
  N -> (shen-jit.bit-or (shen-jit.shift-left (shen-jit.bit-and N 255) 8)
                      (shen-jit.shift-right N 8)))

(define u16-be
  {view --> fixnum --> fixnum}
  V I -> (let Checked (check V)
           (swap16 (shen-jit.u16 (view.owner Checked) (field-offset Checked I 2)))))

(define u32-be
  {view --> fixnum --> fixnum}
  V I -> (let Checked (check V)
           (shen-jit.bswap32 (shen-jit.u32 (view.owner Checked) (field-offset Checked I 4)))))

(define u16-be->
  {view --> fixnum --> fixnum --> view}
  V I Value ->
    (let Checked (check V)
         At (field-offset Checked I 2)
      (if (= (shen-jit.shift-right Value 16) 0)
          (do (shen-jit.u16! (view.owner Checked) At (swap16 Value)) V)
          (error "buffer: ~S does not fit in an unsigned 16-bit field" Value))))

(define u32-be->
  {view --> fixnum --> fixnum --> view}
  V I Value ->
    (let Checked (check V)
         At (field-offset Checked I 4)
      (if (= (shen-jit.shift-right Value 32) 0)
          (do (shen-jit.u32! (view.owner Checked) At (shen-jit.bswap32 Value)) V)
          (error "buffer: ~S does not fit in an unsigned 32-bit field" Value))))

\\ Little-endian and signed fields. The primitives read and write the machine's order, which is
\\ little-endian on every platform this runs on; a big-endian signed field is its unsigned 32 bits,
\\ sign-extended. A store checks its value as u16-be-> does, before any byte changes.
(define u16-le
  {view --> fixnum --> fixnum}
  V I -> (let Checked (check V)
           (shen-jit.u16 (view.owner Checked) (field-offset Checked I 2))))

(define u32-le
  {view --> fixnum --> fixnum}
  V I -> (let Checked (check V)
           (shen-jit.u32 (view.owner Checked) (field-offset Checked I 4))))

(define s32-le
  {view --> fixnum --> fixnum}
  V I -> (let Checked (check V)
           (shen-jit.s32 (view.owner Checked) (field-offset Checked I 4))))

(define s32-be
  {view --> fixnum --> fixnum}
  V I -> (let Checked (check V)
           (fx- (shen-jit.bit-xor (shen-jit.bswap32 (shen-jit.u32 (view.owner Checked) (field-offset Checked I 4)))
                                  2147483648)
                2147483648)))

(define f64-le
  {view --> fixnum --> float}
  V I -> (let Checked (check V)
           (shen-jit.f64 (view.owner Checked) (field-offset Checked I 8))))

(define u16-le->
  {view --> fixnum --> fixnum --> view}
  V I Value ->
    (let Checked (check V)
         At (field-offset Checked I 2)
      (if (= (shen-jit.shift-right Value 16) 0)
          (do (shen-jit.u16! (view.owner Checked) At Value) V)
          (error "buffer: ~S does not fit in an unsigned 16-bit field" Value))))

(define u32-le->
  {view --> fixnum --> fixnum --> view}
  V I Value ->
    (let Checked (check V)
         At (field-offset Checked I 4)
      (if (= (shen-jit.shift-right Value 32) 0)
          (do (shen-jit.u32! (view.owner Checked) At Value) V)
          (error "buffer: ~S does not fit in an unsigned 32-bit field" Value))))

(define s32-le->
  {view --> fixnum --> fixnum --> view}
  V I Value ->
    (let Checked (check V)
         At (field-offset Checked I 4)
         N (shen-jit.bit-or Value 0)
      (if (and (fx>= N -2147483648) (fx<= N 2147483647))
          (do (shen-jit.s32! (view.owner Checked) At N) V)
          (error "buffer: ~S does not fit in a signed 32-bit field" Value))))

(define s32-be->
  {view --> fixnum --> fixnum --> view}
  V I Value ->
    (let Checked (check V)
         At (field-offset Checked I 4)
         N (shen-jit.bit-or Value 0)
      (if (and (fx>= N -2147483648) (fx<= N 2147483647))
          (do (shen-jit.u32! (view.owner Checked) At (shen-jit.bswap32 (shen-jit.bit-and N 4294967295))) V)
          (error "buffer: ~S does not fit in a signed 32-bit field" Value))))

(define f64-le->
  {view --> fixnum --> float --> view}
  V I Value ->
    (let Checked (check V)
         At (field-offset Checked I 8)
      (do (shen-jit.f64! (view.owner Checked) At Value) V)))

(define wrap
  {storage --> view}
  Storage -> (view.make Storage 0 (storage-length Storage)))

(define new
  {fixnum --> view}
  N -> (wrap (shen-jit.bytes (index N))))

)
