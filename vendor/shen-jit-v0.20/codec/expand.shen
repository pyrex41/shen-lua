\\ Binary codecs: records whose fields follow one another, each read from where the one before it ended.
\\
\\   (defcodec png-chunk
\\     (length : u32-be (max 16777216))
\\     (kind : bytes 4)
\\     (data : bytes length)
\\     (crc : u32-be))
\\
\\ defines a struct png-chunk of the fields that are not said by others, here kind, data and crc, and:
\\
\\   (png-chunk.validate V I)        where the record at I of view V ends, or -1; it allocates nothing
\\   (png-chunk.parse V I)           (:result.ok (@p Chunk End)), or (:result.err Reason)
\\   (png-chunk.encoded-size C)      how many bytes the record takes
\\   (png-chunk.write! C V I)        writes it at I: (:result.ok End), or (:result.err Reason)
\\   (png-chunk.encode C)            (:result.ok View) of a new view of the record, or (:result.err Reason)
\\
\\ and validate-within and parse-within, which take where the record must end by. length says how long
\\ data is, and nothing else, so it is not stored: (png-chunk.length C) is data's length, and is written
\\ so. Every read is after a test that the bytes are there, written as a subtraction that cannot
\\ overflow: (fx<= Width (fx- End P)). Under (tc +), where buffer's contracts bind, the definitions
\\ are define-checked, with what they need and promise, so that refine proves every read, slice and
\\ write inside its view, and a caller's loop over validate. docs/codec.md has the fields.

(defstruct codec.field
  name shape options min max where var
  (mutable role)
  (mutable needed))

\\ ---------------------------------------------------------------------------
\\ Scalars: their widths, types, ranges, and how they are read and written.

(define codec.scalar?
  K -> (element? K [u8 u16-be u16-le u32-be u32-le s32-be s32-le f64-le u64-le u64-be]))

(define codec.integer?
  K -> (element? K [u8 u16-be u16-le u32-be u32-le s32-be s32-le]))

(define codec.width
  u8 -> 1
  u16-be -> 2
  u16-le -> 2
  f64-le -> 8
  u64-le -> 8
  u64-be -> 8
  _ -> 4)

(define codec.type
  f64-le -> float
  u64-le -> word.t
  u64-be -> word.t
  _ -> fixnum)

(define codec.range
  u8 -> [0 255]
  u16-be -> [0 65535]
  u16-le -> [0 65535]
  u32-be -> [0 4294967295]
  u32-le -> [0 4294967295]
  s32-be -> [-2147483648 2147483647]
  s32-le -> [-2147483648 2147483647])

\\ A 64-bit word is two 32-bit halves, which buffer reads and refine knows the bounds of.
(define codec.read
  V P u64-le -> [word.bit-or [word.shl [word.of [buffer.u32-le V (codec.at P 4)]] 32] [word.of [buffer.u32-le V P]]]
  V P u64-be -> [word.bit-or [word.shl [word.of [buffer.u32-be V P]] 32] [word.of [buffer.u32-be V (codec.at P 4)]]]
  V P K -> [(intern (cn "buffer." (str K))) V P])

(define codec.write
  V P u64-le X -> [do [buffer.u32-le-> V P (codec.low X)] [buffer.u32-le-> V (codec.at P 4) (codec.high X)]]
  V P u64-be X -> [do [buffer.u32-be-> V P (codec.high X)] [buffer.u32-be-> V (codec.at P 4) (codec.low X)]]
  V P K X -> [(intern (cn "buffer." (cn (str K) "->"))) V P X])

(define codec.low
  X -> [shen-jit.bit-and [word.to-fixnum [word.bit-and X [word.of 4294967295]]] 4294967295])

(define codec.high
  X -> [shen-jit.bit-and [word.to-fixnum [word.shr X 32]] 4294967295])

(define codec.at
  P 0 -> P
  P N -> [fx+ P N])

\\ Whether a value fits its kind, which a write tests first: a word or a float always does.
(define codec.fits
  K X -> (let Range (codec.range K) [and [fx<= (hd Range) X] [fx<= X (hd (tl Range))]])
    where (codec.integer? K)
  _ _ -> true)

\\ ---------------------------------------------------------------------------
\\ Reading a declaration. Each field is (Name : Kind Argument ... Option ...), as a codec.field whose
\\ shape is [scalar K], [const K Value], [magic Bytes Text], [bytes Length], [codec C],
\\ [repeat Count C], [repeat-bytes Length C] or [switch Tag Alternatives].

(defmacro codec.macro
  [defcodec Name | Fields] -> (codec.expand (codec.literal Name) (map (fn codec.literal) Fields)))

\\ What a namespace protected, as written.
(define codec.literal
  [protect X] -> X
  [X | Y] -> (map (fn codec.literal) [X | Y])
  X -> X)

(set codec.*checked* false)
(set codec.*derived* [])

(define codec.expand
  Name Specs -> (let _ (if (and (symbol? Name) (not (variable? Name))) Name (error "defcodec: ~S is not a name" Name))
                     _ (if (empty? Specs) (error "defcodec: ~A has no fields" Name) Name)
                     _ (set codec.*checked* (codec.refine?))
                     Names (map (/. S (codec.spec-name Name S)) Specs)
                     Fields (codec.read-fields Name Specs Names [])
                     _ (map (/. F (codec.field.role-> F (codec.role Fields F))) Fields)
                     _ (map (/. F (codec.field.needed-> F (codec.needed? Fields F))) Fields)
                     _ (set codec.*derived* (mapcan (/. F (if (cons? (codec.field.role F)) [(codec.field.name F)] [])) Fields))
                     _ (put Name codec.fields Fields)
                     _ (put Name codec.checked (value codec.*checked*))
                     _ (put Name codec.min-size (codec.min-size Fields))
                     _ (put Name codec.loaded false)
                  [package null [] | (append (codec.needs Name Fields) (codec.definitions Name Fields) [[codec.%loaded Name]])]))

\\ A file is expanded whole before it loads, so a codec is known to those after it as it expands. What
\\ a record holds must also have loaded, as one whose load failed has not all its definitions.
(define codec.needs
  C Fields -> (mapcan (/. F (map (/. E [codec.%needs C E]) (codec.held (codec.field.shape F)))) Fields))

(define codec.held
  [codec E] -> [E]
  [repeat _ E] -> [E]
  [repeat-bytes _ E] -> [E]
  [switch _ Alternatives] -> (map (/. A (hd (tl A))) Alternatives)
  _ -> [])

(define codec.spec-name
  C [F Colon Kind | _] -> F where (and (= Colon (intern ":")) (symbol? F) (not (variable? F)))
  C Spec -> (error "defcodec: ~A has ~R, which is not (Field : Kind ...)" C Spec))

(define codec.has-kind?
  [_ _ _ | _] -> true
  _ -> false)

(define codec.read-fields
  _ [] _ Earlier -> (reverse Earlier)
  C [[F _ Kind | Args] | Specs] Names Earlier
  -> (do (codec.check-name C F Earlier)
         (codec.read-fields C Specs Names [(codec.field-of C F Kind Args Names (reverse Earlier)) | Earlier])))

\\ The names that defcodec makes of a codec's own, which a field's reader would replace.
(define codec.check-name
  C F Earlier -> (cases (element? F (map (fn codec.field.name) Earlier)) (error "defcodec: ~A has two fields named ~A" C F)
                        (= F (intern "_")) (error "defcodec: ~A has a field named _, and fields that are padding are not in this version" C)
                        (element? F [make validate validate-within parse parse-within encoded-size write! encode])
                        (error "defcodec: ~A.~A is what defcodec defines, and cannot name a field" C F)
                        true F))

(define codec.field-of
  C F Kind Args Names Earlier
  -> (let Read (codec.shape C F Kind Args Earlier)
          Shape (hd Read)
          Options (tl Read)
          Min (codec.option C F min Options)
          Max (codec.option C F max Options)
          Where (codec.option C F where Options)
          _ (codec.check-options C F Shape Options Min Max Where)
          _ (if (= Where none) skip (codec.check-where C F Where Names (codec.scalars Earlier)))
       (codec.field.make F Shape Options Min Max Where (gensym (protect X)) stored false)))

\\ [Shape | Options].
(define codec.shape
  C F Kind Options _ -> [[scalar Kind] | Options] where (codec.scalar? Kind)
  C F const [Text] _ -> [[magic (codec.bytes-of Text) Text]] where (and (string? Text) (not (= Text "")))
  C F const [K Value] _ -> [[const K Value]]
    where (and (codec.integer? K) (shen-jit.fixnum? Value) (<= (hd (codec.range K)) Value) (<= Value (hd (tl (codec.range K)))))
  C F const Args _ -> (error "defcodec: ~A.~A is (const Text) or (const Kind Value), with a value that fits, not ~R" C F Args)
  C F bytes [Length | Options] Earlier -> [[bytes (codec.formula C F Length Earlier)] | Options]
  C F repeat [Count E | Options] Earlier -> [[repeat (codec.formula C F Count Earlier) (codec.known C F E)] | Options]
  C F repeat-bytes [Length E | Options] Earlier -> [[repeat-bytes (codec.formula C F Length Earlier) (codec.known C F E)] | Options]
  C F switch [Tag | Alternatives] Earlier
  -> (let T (codec.tag C F Tag Earlier)
       [[switch T (codec.alternatives C F (codec.kind-of T Earlier) Alternatives [] [])]])
  C F Kind [] _ -> [[codec (codec.known C F Kind)]]
  C F Kind _ _ -> (error "defcodec: ~A.~A is of ~A, which is no scalar, const, bytes, repeat, repeat-bytes, switch or codec" C F Kind))

(define codec.bytes-of
  Text -> (let B (shen-jit.string->bytes Text) (codec.bytes-from B 0 (shen-jit.bytes-length B))))

(define codec.bytes-from
  B I N -> (if (= I N) [] [(shen-jit.u8 B I) | (codec.bytes-from B (+ I 1) N)]))

(define codec.known
  C F E -> (error "defcodec: ~A.~A names ~A, which is not a codec defined before it" C F E)
    where (empty? (shen-jit.property E codec.fields []))
  C F E -> (error "defcodec: ~A.~A names ~A, which refine did not check, so it cannot prove what this one calls of it" C F E)
    where (and (value codec.*checked*) (not (get E codec.checked)))
  _ _ E -> E)

\\ A length or count that some values of the fields it names make 0 or more, and that fits a fixnum, as
\\ each step on the way to it does: generic arithmetic over the least and greatest values raises where
\\ one would not.
(define codec.formula
  C F X Earlier
  -> (let Formula (codec.linear C F X Earlier)
          Span (trap-error (codec.span Formula Earlier)
                           (/. E (error "defcodec: ~A.~A has ~R, which may not fit a fixnum" C F X)))
       (if (< (hd (tl Span)) 0)
           (error "defcodec: ~A.~A has ~R, which is below 0 whatever is read" C F X)
           Formula)))

\\ An integer, an integer field before it, sums and differences of those, and products, masks and
\\ shifts to the right of those by a constant, which keeps it within what smt decides.
(define codec.linear
  _ _ N _ -> N where (shen-jit.fixnum? N)
  C F X Earlier -> X where (element? X (map (fn codec.field.name) (codec.integers Earlier)))
  C F [Op A B] Earlier -> [Op (codec.linear C F A Earlier) (codec.linear C F B Earlier)] where (element? Op [fx+ fx-])
  C F [fx* N B] Earlier -> [fx* N (codec.linear C F B Earlier)] where (shen-jit.fixnum? N)
  C F [fx* A N] Earlier -> [fx* (codec.linear C F A Earlier) N] where (shen-jit.fixnum? N)
  C F [shen-jit.bit-and A N] Earlier -> [shen-jit.bit-and (codec.linear C F A Earlier) N] where (codec.mask? N)
  C F [shen-jit.shift-right A N] Earlier -> [shen-jit.shift-right (codec.linear C F A Earlier) N]
    where (and (shen-jit.fixnum? N) (>= N 0) (<= N 32))
  C F X _ -> (error "defcodec: ~A.~A has ~R, which is not an integer field before it, a constant, fx+ or fx- of those, or fx*, a mask or a shift to the right by a constant" C F X))

\\ The least and the greatest value of a formula, from what each field's kind holds.
(define codec.span
  N _ -> [N N] where (shen-jit.fixnum? N)
  [Op A B] Fs -> (codec.span-of Op (codec.span A Fs) (codec.span B Fs)) where (element? Op [fx+ fx-])
  [fx* N B] Fs -> (codec.scaled N (codec.span B Fs)) where (shen-jit.fixnum? N)
  [fx* A N] Fs -> (codec.scaled N (codec.span A Fs))
  [shen-jit.bit-and A N] Fs -> (do (codec.span A Fs) [0 N])
  [shen-jit.shift-right A N] Fs -> (map (/. X (shen-jit.shift-right X N)) (codec.span A Fs))
  X Fs -> (codec.range (codec.kind-of X Fs)))

(define codec.span-of
  fx+ [A B] [C D] -> [(+ A C) (+ B D)]
  fx- [A B] [C D] -> [(- A D) (- B C)])

(define codec.scaled
  N [A B] -> (if (>= N 0) [(* N A) (* N B)] [(* N B) (* N A)]))

(define codec.kind-of
  X [F | Fs] -> (if (= (codec.field.name F) X) (hd (tl (codec.field.shape F))) (codec.kind-of X Fs)))

\\ Ones, up to 32 of them, which refine reads as a remainder.
(define codec.mask?
  N -> (and (shen-jit.fixnum? N) (> N 0) (<= N 4294967295) (= 0 (shen-jit.bit-and N (+ N 1)))))

(define codec.tag
  C F Tag Earlier -> Tag where (element? Tag (map (fn codec.field.name) (codec.integers Earlier)))
  C F Tag _ -> (error "defcodec: ~A.~A switches on ~R, which is not an integer field before it" C F Tag))

\\ Each (Value Codec), of a tag of kind K.
(define codec.alternatives
  C F _ [] [] _ -> (error "defcodec: ~A.~A is a switch with no alternatives" C F)
  _ _ _ [] Seen _ -> (reverse Seen)
  C F K [[Value E] | Alternatives] Seen Codecs
  -> (cases (not (shen-jit.fixnum? Value)) (error "defcodec: ~A.~A has an alternative for ~R, which is not an integer" C F Value)
            (or (< Value (hd (codec.range K))) (> Value (hd (tl (codec.range K)))))
            (error "defcodec: ~A.~A has an alternative for ~A, which a ~A cannot hold" C F Value K)
            (element? Value (map (fn hd) Seen)) (error "defcodec: ~A.~A has two alternatives for ~A" C F Value)
            (element? E Codecs) (error "defcodec: ~A.~A has ~A for two values, and a switch's value is told by its codec" C F E)
            true (codec.alternatives C F K Alternatives [[Value (codec.known C F E)] | Seen] [E | Codecs]))
  C F _ [X | _] _ _ -> (error "defcodec: ~A.~A has ~R, which is not (Value Codec)" C F X))

(define codec.integers
  Fields -> (mapcan (/. F (if (codec.integer-field? F) [F] [])) Fields))

(define codec.integer-field?
  F -> (let S (codec.field.shape F)
         (or (and (= (hd S) scalar) (codec.integer? (hd (tl S)))) (= (hd S) const))))

(define codec.scalars
  Fields -> (mapcan (/. F (if (element? (hd (codec.field.shape F)) [scalar const]) [F] [])) Fields))

\\ (max N), (min N) and (where Test), each once.
(define codec.option
  C F Key Options -> (let Found (mapcan (/. O (if (and (cons? O) (= (hd O) Key)) [O] [])) Options)
                       (cases (empty? Found) none
                              (cons? (tl Found)) (error "defcodec: ~A.~A has (~A ...) twice" C F Key)
                              (and (= Key where) (= (length (hd Found)) 2)) (hd (tl (hd Found)))
                              (and (= (length (hd Found)) 2) (shen-jit.fixnum? (hd (tl (hd Found))))) (hd (tl (hd Found)))
                              true (error "defcodec: ~A.~A has ~R, where (~A ~A) is expected" C F (hd Found) Key
                                          (if (= Key where) "Test" "Integer")))))

(define codec.check-options
  C F Shape Options Min Max Where
  -> (cases (not (empty? (difference (map (/. O (if (cons? O) (hd O) O)) Options) [min max where])))
            (error "defcodec: ~A.~A has options ~R, of which only (min N), (max N) and (where Test) are" C F Options)
            (and (= (hd Shape) scalar) (not (codec.integer? (hd (tl Shape)))) (not (= [Min Max] [none none])))
            (error "defcodec: ~A.~A is not an integer, so it has no (min N) or (max N); (where Test) tests it" C F)
            (and (not (= Where none)) (not (= (hd Shape) scalar)))
            (error "defcodec: ~A.~A has (where Test), which only a scalar has: bound a length or count by (min N) and (max N)" C F)
            (and (element? (hd Shape) [codec switch]) (not (= [Min Max] [none none])))
            (error "defcodec: ~A.~A has a (min N) or (max N), which only a scalar, bytes or a repeat has" C F)
            true F))

\\ A test may name its own field and the scalars before it, nothing later or that is not one.
(define codec.check-where
  C F Test Names Earlier
  -> (let Allowed [F | (map (fn codec.field.name) Earlier)]
          Named (intersection (codec.symbols Test) Names)
          Others (difference Named Allowed)
       (if (empty? Others)
           Test
           (error "defcodec: ~A.~A tests ~A, which is not this field or a scalar before it" C F (hd Others)))))

\\ The symbols an expression has where a value is, not those it calls.
(define codec.symbols
  X -> [X] where (symbol? X)
  [F | Args] -> (append (if (cons? F) (codec.symbols F) []) (mapcan (fn codec.symbols) Args))
  _ -> [])

\\ ---------------------------------------------------------------------------
\\ Which scalars are stored. One that a single later field names, as a length, a count or a tag, and
\\ nothing else does, is that field's: [length G], [count G], [byte-size G] or [tag G]. Any other
\\ is stored, and a write tests that what it says holds.

(define codec.role
  Fields F -> (let Uses (codec.uses-of (codec.field.name F) Fields)
                (if (and (codec.integer-field? F) (= (hd (codec.field.shape F)) scalar)
                         (cons? Uses) (empty? (tl Uses)) (cons? (hd Uses)))
                    (hd Uses)
                    (if (element? (hd (codec.field.shape F)) [const magic]) const stored))))

\\ Each use of F by another field: [How G] if G names it alone as its length, count or tag, else bare.
(define codec.uses-of
  Name Fields -> (mapcan (/. G (if (= (codec.field.name G) Name) [] (codec.uses-in Name G))) Fields))

(define codec.uses-in
  Name G -> (append (codec.use-in Name (codec.field.name G) (codec.field.shape G))
                    (if (= (codec.field.where G) none) [] (codec.named Name (codec.field.where G)))))

(define codec.use-in
  Name G [bytes Name] -> [[length G]]
  Name G [repeat Name _] -> [[count G]]
  Name G [repeat-bytes Name _] -> [[byte-size G]]
  Name G [switch Name _] -> [[tag G]]
  Name G [bytes X] -> (codec.named Name X)
  Name G [repeat X _] -> (codec.named Name X)
  Name G [repeat-bytes X _] -> (codec.named Name X)
  _ _ _ -> [])

(define codec.named
  Name X -> (mapcan (/. S (if (= S Name) [bare] [])) (codec.symbols X)))

\\ Whether validate reads a scalar: one that is tested, or named by another field.
(define codec.needed?
  Fields F -> (or (not (= [(codec.field.min F) (codec.field.max F) (codec.field.where F)] [none none none]))
                  (cons? (codec.uses-of (codec.field.name F) Fields))))

(define codec.stored?
  F -> (= (codec.field.role F) stored))

\\ The fewest bytes a record can take: a repeat of a codec that can take none must say how many it
\\ allows, and a repeat over a number of bytes needs elements of at least one, or it would not end.
(define codec.min-size
  [] -> 0
  [F | Fs] -> (+ (codec.least F (codec.field.shape F)) (codec.min-size Fs)))

(define codec.least
  F [scalar K] -> (codec.width K)
  F [const K _] -> (codec.width K)
  F [magic Bytes _] -> (length Bytes)
  F [bytes N] -> (codec.at-least N F)
  F [codec E] -> (get E codec.min-size)
  F [repeat N E] -> (* (codec.at-least N F) (get E codec.min-size))
  F [repeat-bytes N E] -> (codec.at-least N F)
  F [switch _ Alternatives] -> (codec.smallest (map (/. A (get (hd (tl A)) codec.min-size)) Alternatives)))

(define codec.at-least
  N _ -> N where (shen-jit.fixnum? N)
  _ F -> (let Min (codec.field.min F) (if (shen-jit.fixnum? Min) (if (> Min 0) Min 0) 0)))

(define codec.smallest
  [X] -> X
  [X | Xs] -> (let Y (codec.smallest Xs) (if (< X Y) X Y)))

(define codec.check-repeats
  C [] -> true
  C [F | Fs] -> (do (codec.check-repeat C F (codec.field.shape F)) (codec.check-repeats C Fs)))

(define codec.check-repeat
  C F [repeat N E] -> (error "defcodec: ~A.~A repeats ~A, which can take no bytes, so it needs (max N)" C (codec.field.name F) E)
    where (and (= 0 (get E codec.min-size)) (not (shen-jit.fixnum? N)) (= (codec.field.max F) none))
  C F [repeat-bytes _ E] -> (error "defcodec: ~A.~A repeats ~A over bytes, and an element that takes none would not end it" C (codec.field.name F) E)
    where (= 0 (get E codec.min-size))
  _ _ _ -> true)

\\ ---------------------------------------------------------------------------
\\ What it makes.

(define codec.name
  C Suffix -> (intern (cn (str C) (cn "." Suffix))))

(define codec.test
  C -> (intern (cn (str C) "?")))

(define codec.reader
  C F -> (codec.name C (str F)))

(define codec.helper
  C F Suffix -> (intern (@s (str C) "." (str F) ".%" Suffix)))

\\ Whether refine checks what is made here: under (tc +), where buffer's contracts bind, against which
\\ it proves the reads, slices and writes: in the module that is loading if that requires
\\ buffer/contracts itself, and everywhere if no module is, as in the REPL.
(define codec.refine?
  -> (and (tc?) (element? buffer/contracts (shen-jit.module.loaded-list))
          (codec.bound? (shen-jit.module.loading-list))))

(define codec.bound?
  [] -> true
  [Here | _] -> (element? buffer/contracts (assoc Here (shen-jit.module.requires-list))))

\\ A definition: define-checked with its contract where refine checks, define otherwise. A signature
\\ is a list of [Name Type], Name none where nothing is said of it, the result last.
(define codec.definition
  F Signature Requires Ensures Clauses
  -> (if (and (value codec.*checked*) (or (cons? Requires) (cons? Ensures)))
         [define-checked F | (append (codec.signature Signature true)
                                     (codec.section requires Requires)
                                     (codec.section ensures Ensures)
                                     Clauses)]
         [define F | (append (codec.signature Signature false) Clauses)]))

\\ A definition that code outside the codec calls, with a range that it needs: where refine checks, one
\\ define-checked. Elsewhere two: F, which tests the range, as a checked one does when untyped code
\\ calls it, so that a record that reads nothing is not taken from outside its view, and F.%body,
\\ which does not, for the calls of codecs, which meet it.
(define codec.entry
  F Signature Requires Ensures Clauses Refusal
  -> [(codec.definition F Signature Requires Ensures Clauses)] where (value codec.*checked*)
  F Signature Requires _ Clauses Refusal
  -> (let Args (codec.arguments Clauses)
       [(codec.definition (codec.body F) Signature [] [] Clauses)
        (codec.definition F Signature [] []
          (append Args [-> (codec.unless-refused Requires [(codec.body F) | Args] Refusal)]))]))

(define codec.arguments
  [X | Xs] -> (if (= X (intern "->")) [] [X | (codec.arguments Xs)]))

(define codec.body
  F -> (intern (@s (str F) ".%body")))

\\ What a codec calls of E's, for a range that holds: an entry itself where refine checked E, and
\\ its body elsewhere.
(define codec.inner
  E S -> (if (get E codec.checked) (codec.name E S) (codec.body (codec.name E S))))

\\ validate and parse: the record at Offset, up to the view's end, which is read once.
(define codec.whole
  C S Within Result Ensures
  -> (codec.definition (codec.name C S) [[(protect V) buffer.view] [(protect Offset) fixnum] Result]
       [[fx<= 0 (protect Offset)] [fx<= (protect Offset) [buffer.length (protect V)]]] Ensures
       [(protect V) (protect Offset) -> [(codec.name C Within) (protect V) (protect Offset) [buffer.length (protect V)]]])
    where (value codec.*checked*)
  C S Within Result _
  -> (codec.definition (codec.name C S) [[(protect V) buffer.view] [(protect Offset) fixnum] Result] [] []
       [(protect V) (protect Offset)
        -> [let (protect End) [buffer.length (protect V)]
             (codec.unless-refused [[fx<= 0 (protect Offset)] [fx<= (protect Offset) (protect End)]]
               [(codec.body (codec.name C Within)) (protect V) (protect Offset) (protect End)]
               [codec.refuse (codec.name C S) (protect Offset) (protect End) (protect V)])]]))

(define codec.unless-refused
  [] Body _ -> Body
  [Test | Tests] Body Refusal -> [if Test (codec.unless-refused Tests Body Refusal) Refusal])

(define codec.signature
  Parts Named -> [(intern "{") | (append (codec.parts Parts Named) [(intern "}")])])

(define codec.parts
  [Part] Named -> (codec.part Part Named)
  [Part | Parts] Named -> (append (codec.part Part Named) [--> | (codec.parts Parts Named)]))

(define codec.part
  [none Type] _ -> [Type]
  [Name Type] true -> [Name (intern ":") Type]
  [_ Type] false -> [Type])

(define codec.section
  _ [] -> []
  Key Conditions -> [(intern "{") Key | (append Conditions [(intern "}")])])

\\ What a view's range needs, and what a validate promises.
(define codec.within
  -> [[fx<= 0 (protect Offset)] [fx<= (protect Offset) (protect End)] [fx<= (protect End) [buffer.length (protect V)]]])

(define codec.ends-within
  Limit -> [[or [fx= (protect R) -1] [and [fx<= (protect Offset) (protect R)] [fx<= (protect R) Limit]]]])

(define codec.writable
  -> [[fx<= 0 (protect Offset)] [fx<= (protect Offset) [buffer.length (protect V)]]])

(define codec.parsed
  T -> [result.t [string * [T * fixnum]]])

(define codec.definitions
  C Fields -> (do (codec.check-repeats C Fields)
                  (append (codec.unions C Fields)
                          [[defstruct C | (mapcan (/. F (if (codec.stored? F) [(codec.slot C F)] [])) Fields)]]
                          (codec.tag-helpers C Fields)
                          (codec.size-helpers C Fields)
                          (codec.getters C Fields)
                          [(codec.encoded-size C Fields)]
                          (codec.validate-helpers C Fields)
                          (codec.validate-within C Fields)
                          [(codec.whole C "validate" "validate-within" [(protect R) fixnum]
                             (codec.ends-within [buffer.length (protect V)]))]
                          (codec.parse-helpers C Fields)
                          (codec.parse-within C Fields)
                          [(codec.whole C "parse" "parse-within" [none (codec.parsed C)] [])]
                          (codec.write-helpers C Fields)
                          (codec.write! C Fields)
                          [(codec.definition (codec.name C "encode") [[none C] [none [result.t [string * buffer.view]]]] [] []
                             [(protect Rec) -> [let (protect Out) [buffer.new [(codec.name C "encoded-size") (protect Rec)]]
                                                 [result.bind [(codec.inner C "write!") (protect Rec) (protect Out) 0]
                                                              [lambda (protect End) [result.ok (protect Out)]]]]])])))

(define codec.slot
  C F -> [(codec.field.name F) (intern ":") (codec.slot-type C F (codec.field.shape F))])

(define codec.slot-type
  _ _ [scalar K] -> (codec.type K)
  _ _ [bytes _] -> buffer.view
  _ _ [codec E] -> E
  _ _ [repeat _ E] -> [list E]
  _ _ [repeat-bytes _ E] -> [list E]
  C F [switch _ _] -> (codec.reader C (codec.field.name F)))

\\ A switch's field is of a union of its alternatives' codecs, named as its reader is.
(define codec.unions
  C Fields -> (mapcan (/. F (codec.union C F (codec.field.shape F))) Fields))

(define codec.union
  C F [switch _ Alternatives] -> [[struct.union (codec.reader C (codec.field.name F)) | (map (/. A (hd (tl A))) Alternatives)]]
  _ _ _ -> [])

\\ Each alternative's value, from its codec.
(define codec.tag-helpers
  C Fields -> (mapcan (/. F (codec.tag-helper C (codec.field.name F) (codec.field.shape F))) Fields))

(define codec.tag-helper
  C F [switch _ Alternatives]
  -> [[define (codec.helper C F "tag") (intern "{") (codec.reader C F) --> fixnum (intern "}")
        | (append (mapcan (/. A [(protect B) -> (hd A) where [(codec.test (hd (tl A))) (protect B)]]) Alternatives)
                  [_ -> [error (make-string "~A.~A: not one of its alternatives" C F)]])]]
  _ _ _ -> [])

\\ What a repeat's elements, or a switch's alternative, take, which encoded-size adds.
(define codec.size-helpers
  C Fields -> (mapcan (/. F (codec.size-helper C (codec.field.name F) (codec.field.shape F))) Fields))

(define codec.size-helper
  C F [switch _ Alternatives]
  -> [(codec.definition (codec.helper C F "size")
        [[none (codec.reader C F)] [(protect R) fixnum]] [] [[fx<= 0 (protect R)]]
        (append (mapcan (/. A [(protect B) -> [(codec.name (hd (tl A)) "encoded-size") [codec.%cast (protect B)]]
                                 where [(codec.test (hd (tl A))) (protect B)]])
                        Alternatives)
                [_ -> [error (make-string "~A.~A: not one of its alternatives" C F)]]))]
  C F [Repeat _ E]
  -> [(codec.definition (codec.helper C F "size")
        [[none [list E]] [(protect Acc) fixnum] [(protect R) fixnum]] [[fx<= 0 (protect Acc)]] [[fx<= (protect Acc) (protect R)]]
        [[] (protect Acc) -> (protect Acc)
         [cons (protect X) (protect Xs)] (protect Acc)
         -> [(codec.helper C F "size") (protect Xs) [fx+ (protect Acc) [(codec.name E "encoded-size") (protect X)]]]])]
    where (element? Repeat [repeat repeat-bytes])
  _ _ _ -> [])

\\ A scalar that another field says: its value, from that field.
(define codec.derived
  C Rec [length G] -> [buffer.length [(codec.reader C G) Rec]]
  C Rec [count G] -> [codec.count [(codec.reader C G) Rec]]
  C Rec [byte-size G] -> [(codec.helper C G "size") [(codec.reader C G) Rec] 0]
  C Rec [tag G] -> [(codec.helper C G "tag") [(codec.reader C G) Rec]])

(define codec.getters
  C Fields -> (mapcan (/. F (if (cons? (codec.field.role F))
                                [[define (codec.reader C (codec.field.name F)) (intern "{") C --> fixnum (intern "}")
                                   (protect Rec) -> (codec.derived C (protect Rec) (codec.field.role F))]]
                                []))
                      Fields))

(define codec.encoded-size
  C Fields -> (let Parts (map (/. F (codec.size-of C F (codec.field.shape F))) Fields)
                   Constant (sum (mapcan (/. P (if (shen-jit.fixnum? P) [P] [])) Parts))
                   Rest (mapcan (/. P (if (shen-jit.fixnum? P) [] [P])) Parts)
                (codec.definition (codec.name C "encoded-size") [[none C] [(protect R) fixnum]] [] [[fx<= 0 (protect R)]]
                  [(protect Rec) -> (codec.sum Constant Rest)])))

(define codec.size-of
  C F [scalar K] -> (codec.width K)
  C F [const K _] -> (codec.width K)
  C F [magic Bytes _] -> (length Bytes)
  C F [bytes _] -> [buffer.length (codec.value-of C F)]
  C F [codec E] -> [(codec.name E "encoded-size") (codec.value-of C F)]
  C F [switch _ _] -> [(codec.helper C (codec.field.name F) "size") (codec.value-of C F)]
  C F _ -> [(codec.helper C (codec.field.name F) "size") (codec.value-of C F) 0])

(define codec.value-of
  C F -> [(codec.reader C (codec.field.name F)) (protect Rec)])

(define codec.sum
  Constant [] -> Constant
  0 [X] -> X
  0 [X | Xs] -> [fx+ X (codec.sum 0 Xs)]
  Constant Xs -> [fx+ Constant (codec.sum 0 Xs)])

\\ ---------------------------------------------------------------------------
\\ Each field's code is made with the code of those after it, given where it ends: K, a function of
\\ that position. Env names the scalars' values: a constant is itself, the others their variables.

(define codec.env
  Fields -> (mapcan (/. F (codec.env-entry F (codec.field.shape F))) Fields))

(define codec.env-entry
  F [const _ Value] -> [[(codec.field.name F) | Value]]
  F [scalar _] -> [[(codec.field.name F) | (codec.field.var F)]]
  _ _ -> [])

(define codec.subst
  Env X -> (let Entry (assoc X Env) (if (empty? Entry) X (tl Entry))) where (symbol? X)
  Env [F | Args] -> [(if (cons? F) (codec.subst Env F) F) | (map (/. A (codec.subst Env A)) Args)]
  _ X -> X)

(define codec.all
  [] -> true
  [P] -> P
  Ps -> [and | Ps])

(define codec.if
  true Then _ -> Then
  Test Then Else -> [if Test Then Else])

\\ The tests of a value: its bounds and its where, given Env.
(define codec.tests
  Env F X -> (codec.all (append (if (= (codec.field.min F) none) [] [[fx<= (codec.field.min F) X]])
                                (if (= (codec.field.max F) none) [] [[fx<= X (codec.field.max F)]])
                                (if (= (codec.field.where F) none) [] [(codec.subst Env (codec.field.where F))]))))

(define codec.room
  N P End -> [fx<= N [fx- End P]])

(define codec.position
  -> (gensym (protect P)))

\\ The options as written, for what an error says.
(define codec.options-text
  F -> (codec.join (map (/. O (make-string "~R" O)) (codec.field.options F))))

(define codec.join
  [] -> ""
  [S] -> S
  [S | Ss] -> (@s S " " (codec.join Ss)))

\\ ---------------------------------------------------------------------------
\\ validate-within: where the record ends, or -1, reading only what a test or a later field needs.

(define codec.validate-within
  C Fields -> (codec.entry (codec.name C "validate-within")
                [[(protect V) buffer.view] [(protect Offset) fixnum] [(protect End) fixnum] [(protect R) fixnum]]
                (codec.within) (codec.ends-within (protect End))
                [(protect V) (protect Offset) (protect End) -> (codec.validate-fields C (codec.env Fields) Fields (protect Offset))]
                (codec.outside C "validate-within")))

(define codec.validate-fields
  _ _ [] P -> P
  C Env [F | Fs] P -> (codec.validate-field C Env F (codec.field.shape F) P (/. Q (codec.validate-fields C Env Fs Q))))

(define codec.validate-field
  C Env F [scalar K] P Next
  -> (let Q (codec.position) X (codec.field.var F) W (codec.width K)
          Rest [let Q (codec.at P W) (Next Q)]
       [if (codec.room W P (protect End))
           (if (codec.field.needed F)
               [let X (codec.read (protect V) P K) (codec.if (codec.tests Env F X) Rest -1)]
               Rest)
           -1])
  C Env F [const K Value] P Next
  -> (let Q (codec.position) W (codec.width K)
       [if (codec.room W P (protect End))
           [if [fx= (codec.read (protect V) P K) Value] [let Q (codec.at P W) (Next Q)] -1]
           -1])
  C Env F [magic Bytes _] P Next
  -> (let Q (codec.position) N (length Bytes)
       [if (codec.room N P (protect End))
           [if (codec.magic Bytes P 0) [let Q (codec.at P N) (Next Q)] -1]
           -1])
  C Env F [bytes N] P Next
  -> (let Q (codec.position) [if (codec.room N P (protect End)) [let Q (codec.at P N) (Next Q)] -1])
    where (and (shen-jit.fixnum? N) (= [(codec.field.min F) (codec.field.max F)] [none none]))
  C Env F [bytes N] P Next
  -> (let Q (codec.position) L (gensym (protect L))
       [let L (codec.subst Env N)
         [if (codec.all (append [[fx<= 0 L]] (codec.bounds F L) [(codec.room L P (protect End))]))
             [let Q [fx+ P L] (Next Q)]
             -1]])
  C Env F [codec E] P Next
  -> (let Q (codec.position)
       [let Q [(codec.inner E "validate-within") (protect V) P (protect End)] [if [fx= Q -1] -1 (Next Q)]])
  C Env F [repeat N E] P Next
  -> (let Q (codec.position) Count (gensym (protect N))
       [let Count (codec.subst Env N)
         [if (codec.all [[fx<= 0 Count] | (codec.bounds F Count)])
             [let Q [(codec.helper C (codec.field.name F) "validate") (protect V) P (protect End) Count]
               [if [fx= Q -1] -1 (Next Q)]]
             -1]])
  C Env F [repeat-bytes N E] P Next
  -> (let Q (codec.position) L (gensym (protect L))
       [let L (codec.subst Env N)
         [if (codec.all (append [[fx<= 0 L]] (codec.bounds F L) [(codec.room L P (protect End))]))
             [let Q [(codec.helper C (codec.field.name F) "validate") (protect V) P [fx+ P L]]
               [if [fx= Q -1] -1 (Next Q)]]
             -1]])
  C Env F [switch Tag Alternatives] P Next
  -> (let Q (codec.position)
       [let Q (codec.dispatch (codec.subst Env Tag) Alternatives P) [if [fx= Q -1] -1 (Next Q)]]))

(define codec.bounds
  F X -> (append (if (= (codec.field.min F) none) [] [[fx<= (codec.field.min F) X]])
                 (if (= (codec.field.max F) none) [] [[fx<= X (codec.field.max F)]])))

(define codec.magic
  Bytes P _ -> (codec.all (codec.magic-tests Bytes P 0)))

(define codec.magic-tests
  [] _ _ -> []
  [B | Bytes] P I -> [[fx= [buffer.u8 (protect V) (codec.at P I)] B] | (codec.magic-tests Bytes P (+ I 1))])

(define codec.dispatch
  _ [] _ -> -1
  T [[Value E] | Alternatives] P
  -> [if [fx= T Value] [(codec.inner E "validate-within") (protect V) P (protect End)] (codec.dispatch T Alternatives P)])

\\ A repeat's elements, counted or up to where its bytes end.
(define codec.validate-helpers
  C Fields -> (mapcan (/. F (codec.validate-helper C (codec.field.name F) (codec.field.shape F))) Fields))

(define codec.validate-helper
  C F [repeat _ E]
  -> (let H (codec.helper C F "validate")
       [(codec.definition H
          [[(protect V) buffer.view] [(protect Offset) fixnum] [(protect End) fixnum] [(protect N) fixnum] [(protect R) fixnum]]
          (codec.within) (codec.ends-within (protect End))
          [(protect V) (protect Offset) (protect End) (protect N)
           -> [if [fx<= (protect N) 0]
                  (protect Offset)
                  [let (protect Q) [(codec.inner E "validate-within") (protect V) (protect Offset) (protect End)]
                    [if [fx= (protect Q) -1] -1 [H (protect V) (protect Q) (protect End) [fx- (protect N) 1]]]]]])])
  C F [repeat-bytes _ E]
  -> (let H (codec.helper C F "validate")
       [(codec.definition H
          [[(protect V) buffer.view] [(protect Offset) fixnum] [(protect End) fixnum] [(protect R) fixnum]]
          (codec.within) (codec.ends-within (protect End))
          [(protect V) (protect Offset) (protect End)
           -> [if [fx>= (protect Offset) (protect End)]
                  (protect Offset)
                  [let (protect Q) [(codec.inner E "validate-within") (protect V) (protect Offset) (protect End)]
                    [if [fx= (protect Q) -1] -1 [H (protect V) (protect Q) (protect End)]]]]])])
  _ _ _ -> [])

\\ ---------------------------------------------------------------------------
\\ parse-within: the record and where it ends, or why there is none. A nested record's end comes in
\\ a result, of which refine knows nothing, so it is tested again: within what it was given.

(define codec.parse-within
  C Fields -> (codec.entry (codec.name C "parse-within")
                [[(protect V) buffer.view] [(protect Offset) fixnum] [(protect End) fixnum] [none (codec.parsed C)]]
                (codec.within) []
                [(protect V) (protect Offset) (protect End) -> (codec.parse-fields C (codec.env Fields) Fields Fields (protect Offset))]
                (codec.outside C "parse-within")))

\\ What an entry says of a range it is given outside its view.
(define codec.outside
  C "write!" -> [codec.refuse (codec.name C "write!") (protect Offset) [buffer.length (protect V)] (protect V)]
  C S -> [codec.refuse (codec.name C S) (protect Offset) (protect End) (protect V)])

(define codec.parse-fields
  C _ All [] P -> [result.ok [@p [(codec.name C "make") | (mapcan (/. F (if (codec.stored? F) [(codec.field.var F)] [])) All)] P]]
  C Env All [F | Fs] P -> (codec.parse-field C Env F (codec.field.shape F) P (/. Q (codec.parse-fields C Env All Fs Q))))

(define codec.fail
  C F Parts -> [result.err (codec.text [(@s (str C) "." (str (codec.name-of F)) ": ") | Parts])])

\\ A field, or its name.
(define codec.name-of
  F -> (if (codec.field? F) (codec.field.name F) F))

\\ Strings, and values made strings, joined by cn: what is known as the code is made is joined then.
(define codec.text
  Parts -> (codec.joined (codec.merged (map (fn codec.part-text) Parts))))

(define codec.part-text
  Part -> Part where (string? Part)
  Part -> (str Part) where (number? Part)
  Part -> [str Part])

(define codec.merged
  [A B | Parts] -> (codec.merged [(cn A B) | Parts]) where (and (string? A) (string? B))
  [A | Parts] -> [A | (codec.merged Parts)]
  [] -> [])

(define codec.joined
  [Part] -> Part
  [Part | Parts] -> [cn Part (codec.joined Parts)])

(define codec.short
  C F P -> (codec.fail C F ["cut short at " P]))

(define codec.parse-field
  C Env F [scalar K] P Next
  -> (let Q (codec.position) X (codec.field.var F) W (codec.width K)
       [if (codec.room W P (protect End))
           [let X (codec.read (protect V) P K)
             (codec.if (codec.tests Env F X)
                       [let Q (codec.at P W) (Next Q)]
                       (codec.fail C F (append (if (codec.integer? K) [X " at "] ["the value at "]) [P " fails " (codec.options-text F)])))]
           (codec.short C F P)])
  C Env F [const K Value] P Next
  -> (let Q (codec.position) X (codec.field.var F) W (codec.width K)
       [if (codec.room W P (protect End))
           [let X (codec.read (protect V) P K)
             [if [fx= X Value] [let Q (codec.at P W) (Next Q)] (codec.fail C F [X " at " P (make-string " is not ~A" Value)])]]
           (codec.short C F P)])
  C Env F [magic Bytes Text] P Next
  -> (let Q (codec.position) N (length Bytes)
       [if (codec.room N P (protect End))
           [if (codec.magic Bytes P 0) [let Q (codec.at P N) (Next Q)] (codec.fail C F [(make-string "not ~S at " Text) P])]
           (codec.short C F P)])
  C Env F [bytes N] P Next
  -> (let Q (codec.position) X (codec.field.var F)
       [if (codec.room N P (protect End)) [let X [buffer.slice (protect V) P N] Q (codec.at P N) (Next Q)] (codec.short C F P)])
    where (and (shen-jit.fixnum? N) (= [(codec.field.min F) (codec.field.max F)] [none none]))
  C Env F [bytes N] P Next
  -> (let Q (codec.position) X (codec.field.var F) L (gensym (protect L))
       [let L (codec.subst Env N)
         (codec.counted C F "length" L P
           [if (codec.room L P (protect End)) [let X [buffer.slice (protect V) P L] Q [fx+ P L] (Next Q)] (codec.short C F P)])])
  C Env F [codec E] P Next
  -> (codec.then C F [(codec.inner E "parse-within") (protect V) P (protect End)] P (protect End) Next)
  C Env F [repeat N E] P Next
  -> (let Count (gensym (protect N))
       [let Count (codec.subst Env N)
         (codec.counted C F "count" Count P
           (codec.then C F [(codec.helper C (codec.field.name F) "parse") (protect V) P (protect End) Count []] P (protect End) Next))])
  C Env F [repeat-bytes N E] P Next
  -> (let L (gensym (protect L))
       [let L (codec.subst Env N)
         (codec.counted C F "length" L P
           [if (codec.room L P (protect End))
               (codec.then C F [(codec.helper C (codec.field.name F) "parse") (protect V) P [fx+ P L] []] P (protect End) Next)
               (codec.short C F P)])])
  C Env F [switch Tag _] P Next
  -> (codec.then C F [(codec.helper C (codec.field.name F) "parse") (protect V) P (protect End) (codec.subst Env Tag)]
                 P (protect End) Next))

\\ A length or count from 0, within its bounds, before Then.
(define codec.counted
  C F What N P Then -> [if [fx<= 0 N]
                           (codec.if (codec.all (codec.bounds F N)) Then
                                     (codec.fail C F [(@s "a " What " of ") N " at " P " fails " (codec.options-text F)]))
                           (codec.fail C F [(@s "a " What " of ") N " at " P " is negative"])])

\\ What is written: a length or count within its bounds, before Then.
(define codec.bounded
  C F What N P Then -> (codec.if (codec.all (codec.bounds F N)) Then
                                 (codec.fail C F [(@s "a " What " of ") N " fails " (codec.options-text F)])))

\\ What a nested parse gives, and the rest from where it ended.
(define codec.then
  C F Call P End Next -> (let Got (gensym (protect Got)) Q (codec.position) X (codec.field.var F)
                           [result.bind Call
                             [lambda Got [let X [fst Got] Q [snd Got]
                                           [if [and [fx<= P Q] [fx<= Q End]] (Next Q) (codec.overran C F P)]]]]))

(define codec.overran
  C F P -> (codec.fail C F ["an end outside its bytes, from " P]))

(define codec.parse-helpers
  C Fields -> (mapcan (/. F (codec.parse-helper C (codec.field.name F) (codec.field.shape F))) Fields))

(define codec.parse-helper
  C F [repeat _ E] -> [(codec.elements C F E [(protect N) fixnum] [fx<= (protect N) 0] [(protect N)] [[fx- (protect N) 1]])]
  C F [repeat-bytes _ E] -> [(codec.elements C F E none [fx>= (protect Offset) (protect End)] [] [])]
  C F [switch _ Alternatives]
  -> [(codec.definition (codec.helper C F "parse")
        [[(protect V) buffer.view] [(protect Offset) fixnum] [(protect End) fixnum] [(protect Tag) fixnum]
         [none (codec.parsed (codec.reader C F))]]
        (codec.within) []
        [(protect V) (protect Offset) (protect End) (protect Tag) -> (codec.alternative C F Alternatives)])]
  _ _ _ -> [])

\\ A repeat's elements, in order, and where they end: N more, or up to End.
(define codec.elements
  C F E Counter Done Count Fewer
  -> (let H (codec.helper C F "parse")
          Got (protect Got) Q (protect Q)
       (codec.definition H
         (append [[(protect V) buffer.view] [(protect Offset) fixnum] [(protect End) fixnum]]
                 (if (= Counter none) [] [Counter])
                 [[none [list E]] [none (codec.parsed [list E])]])
         (codec.within) []
         (append [(protect V) (protect Offset) (protect End)] Count [(protect Acc) ->]
                 [[if Done
                      [result.ok [@p [reverse (protect Acc)] (protect Offset)]]
                      [result.bind [(codec.inner E "parse-within") (protect V) (protect Offset) (protect End)]
                        [lambda Got [let Q [snd Got]
                                      [if [and [fx<= (protect Offset) Q] [fx<= Q (protect End)]]
                                          [H (protect V) Q (protect End) | (append Fewer [[cons [fst Got] (protect Acc)]])]
                                          (codec.overran C F (protect Offset))]]]]]]))))

(define codec.alternative
  C F [] -> (codec.fail C F ["no alternative for " (protect Tag) " at " (protect Offset)])
  C F [[Value E] | Alternatives]
  -> [if [fx= (protect Tag) Value]
         [result.bind [(codec.inner E "parse-within") (protect V) (protect Offset) (protect End)]
                      [lambda (protect Got) [result.ok [@p [fst (protect Got)] [snd (protect Got)]]]]]
         (codec.alternative C F Alternatives)])

\\ ---------------------------------------------------------------------------
\\ write!: each field's value tested, by its kind and its options, and what it says of others; then
\\ written where there is room. A failure leaves what was written before it.

(define codec.write!
  C Fields -> (codec.entry (codec.name C "write!")
                [[none C] [(protect V) buffer.view] [(protect Offset) fixnum] [none [result.t [string * fixnum]]]]
                (codec.writable) []
                [(protect Rec) (protect V) (protect Offset)
                 -> [let | (append [(protect End) [buffer.length (protect V)]]
                                   (mapcan (/. F (codec.write-value C F)) Fields)
                                   [(codec.write-fields C (codec.env Fields) Fields (protect Offset))])]]
                (codec.outside C "write!")))

(define codec.write-value
  C F -> [(codec.field.var F) (codec.value-of C F)] where (codec.stored? F)
  C F -> [(codec.field.var F) (codec.derived C (protect Rec) (codec.field.role F))] where (cons? (codec.field.role F))
  _ _ -> [])

(define codec.write-fields
  _ _ [] P -> [result.ok P]
  C Env [F | Fs] P -> (codec.write-field C Env F (codec.field.shape F) P (/. Q (codec.write-fields C Env Fs Q))))

(define codec.no-room
  C F P -> (codec.fail C F ["no room at " P]))

(define codec.write-field
  C Env F [scalar K] P Next
  -> (let Q (codec.position) X (codec.field.var F) W (codec.width K)
       (codec.if (codec.fits K X)
                 (codec.if (codec.tests Env F X)
                           [if (codec.room W P (protect End))
                               [do (codec.write (protect V) P K X) [let Q (codec.at P W) (Next Q)]]
                               (codec.no-room C F P)]
                           (codec.fail C F (append (if (codec.integer? K) [X] ["the value"]) [(@s " fails " (codec.options-text F))])))
                 (codec.fail C F [X (make-string " does not fit ~A" K)])))
  C Env F [const K Value] P Next
  -> (let Q (codec.position) W (codec.width K)
       [if (codec.room W P (protect End))
           [do (codec.write (protect V) P K Value) [let Q (codec.at P W) (Next Q)]]
           (codec.no-room C F P)])
  C Env F [magic Bytes _] P Next
  -> (let Q (codec.position) N (length Bytes)
       [if (codec.room N P (protect End))
           [do | (append (codec.magic-writes Bytes P 0) [[let Q (codec.at P N) (Next Q)]])]
           (codec.no-room C F P)])
  C Env F [bytes N] P Next
  -> (let Q (codec.position) X (codec.field.var F) L (gensym (protect L))
       [let L [buffer.length X]
         (codec.consistent C F L (codec.says F N Env) "bytes"
           (codec.bounded C F "length" L P
             [if (codec.room L P (protect End))
                 [do [buffer.copy-into! (protect V) P X 0 L] [let Q [fx+ P L] (Next Q)]]
                 (codec.no-room C F P)]))])
  C Env F [codec E] P Next
  -> (codec.written C F [(codec.inner E "write!") (codec.field.var F) (protect V) P] P Next)
  C Env F [repeat N E] P Next
  -> (let Count (gensym (protect N))
       [let Count [codec.count (codec.field.var F)]
         (codec.consistent C F Count (codec.says F N Env) "elements"
           (codec.bounded C F "count" Count P
             (codec.written C F [(codec.helper C (codec.field.name F) "write") (codec.field.var F) (protect V) P] P Next)))])
  C Env F [repeat-bytes N E] P Next
  -> (let L (gensym (protect L))
       [let L [(codec.helper C (codec.field.name F) "size") (codec.field.var F) 0]
         (codec.consistent C F L (codec.says F N Env) "bytes"
           (codec.bounded C F "length" L P
             (codec.written C F [(codec.helper C (codec.field.name F) "write") (codec.field.var F) (protect V) P] P Next)))])
  C Env F [switch Tag _] P Next
  -> (let Said (codec.says F Tag Env)
          Write (codec.written C F [(codec.helper C (codec.field.name F) "write") (codec.field.var F) (protect V) P] P Next)
       (if (= Said none)
           Write
           [if [fx= Said [(codec.helper C (codec.field.name F) "tag") (codec.field.var F)]]
               Write
               (codec.fail C F [(make-string "its alternative is not that of ~A, " Tag) Said])])))

\\ What a length, count or tag says, given Env, or none where it is said by this field.
(define codec.says
  _ X _ -> none where (element? X (value codec.*derived*))
  _ X Env -> (codec.subst Env X))

(define codec.consistent
  _ _ _ none _ Then -> Then
  C F Value Said What Then -> [if [fx= Value Said] Then (codec.fail C F [Value (@s " " What ", not ") Said])])

(define codec.written
  C F Call P Next -> (let Q (codec.position)
                       [result.bind Call [lambda Q [if [and [fx<= P Q] [fx<= Q (protect End)]] (Next Q) (codec.overran C F P)]]]))

(define codec.magic-writes
  [] _ _ -> []
  [B | Bytes] P I -> [[buffer.u8-> (protect V) (codec.at P I) B] | (codec.magic-writes Bytes P (+ I 1))])

\\ A repeat's elements one after another, and a switch's alternative.
(define codec.write-helpers
  C Fields -> (mapcan (/. F (codec.write-helper C (codec.field.name F) (codec.field.shape F))) Fields))

(define codec.write-helper
  C F [switch _ Alternatives]
  -> [(codec.definition (codec.helper C F "write")
        [[none (codec.reader C F)] [(protect V) buffer.view] [(protect Offset) fixnum] [none [result.t [string * fixnum]]]]
        (codec.writable) []
        (append (mapcan (/. A [(protect B) (protect V) (protect Offset)
                                -> [(codec.inner (hd (tl A)) "write!") [codec.%cast (protect B)] (protect V) (protect Offset)]
                                where [(codec.test (hd (tl A))) (protect B)]])
                        Alternatives)
                [_ _ _ -> [error (make-string "~A.~A: not one of its alternatives" C F)]]))]
  C F [Repeat _ E]
  -> (let H (codec.helper C F "write")
          Q (protect Q)
       [(codec.definition H
          [[none [list E]] [(protect V) buffer.view] [(protect Offset) fixnum] [none [result.t [string * fixnum]]]]
          (codec.writable) []
          [[] (protect V) (protect Offset) -> [result.ok (protect Offset)]
           [cons (protect X) (protect Xs)] (protect V) (protect Offset)
           -> [result.bind [(codec.inner E "write!") (protect X) (protect V) (protect Offset)]
                [lambda Q [if [and [fx<= (protect Offset) Q] [fx<= Q [buffer.length (protect V)]]]
                              [H (protect Xs) (protect V) Q]
                              (codec.overran C F (protect Offset))]]]])])
    where (element? Repeat [repeat repeat-bytes])
  _ _ _ -> [])

\\ ---------------------------------------------------------------------------
\\ In a namespace a codec's name is the namespace's, as a struct's is, and so are the codecs it names
\\ and what its tests call. The words of the declaration and its fields' names are literal, wherever
\\ they are written.

(define codec.namespace-syntax
  [defcodec Name | Specs] -> [defcodec Name | (map (/. S (codec.protect-spec S (codec.spec-names Specs))) Specs)]
  Form -> Form)

(define codec.spec-names
  Specs -> (mapcan (/. S (if (and (cons? S) (symbol? (hd S))) [(hd S)] [])) Specs))

(define codec.protect-spec
  [F Colon Kind | Args] Names -> [[protect F] [protect Colon] (codec.protect-kind Kind) | (codec.protect-args Kind Args Names)]
  Spec _ -> Spec)

\\ Where a codec is named, the namespace's name, though a field have it too.
(define codec.protect-args
  K [N E | Options] Names -> [(codec.protect-names N Names) E | (codec.protect-names Options Names)]
    where (element? K [repeat repeat-bytes])
  switch [Tag | Alternatives] Names -> [(codec.protect-names Tag Names) | Alternatives]
  _ Args Names -> (codec.protect-names Args Names))

(define codec.protect-kind
  K -> [protect K] where (codec.word? K)
  K -> K)

(define codec.word?
  K -> (or (codec.scalar? K) (element? K [const bytes repeat repeat-bytes switch min max where])))

(define codec.protect-names
  X Names -> [protect X] where (or (element? X Names) (codec.word? X))
  [X | Y] Names -> (map (/. Z (codec.protect-names Z Names)) [X | Y])
  X _ -> X)

(define codec.introduced-names
  [defcodec Name | Specs]
  -> (let C (codec.literal Name)
       (append (shen-jit.struct.introduced-names [defstruct C])
               (map (/. S (codec.name C S)) ["validate" "validate-within" "parse" "parse-within" "encoded-size" "write!" "encode"
                                             "validate-within.%body" "parse-within.%body" "write!.%body"])
               (mapcan (/. S (if (cons? S) [(codec.reader C (codec.literal (hd S)))] [])) Specs)))
  Form -> (error "defcodec: invalid declaration ~S" Form))

(shen.x.namespaces.register-syntax defcodec (fn codec.namespace-syntax))
(shen.x.namespaces.register-definitions defcodec (fn codec.introduced-names))
(shen.x.namespaces.publish codec [[defcodec | defcodec]])
