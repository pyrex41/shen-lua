\\ The codecs that the codec tests share (lib/codec): loaded under (tc -), under (tc +), and under (tc +) with refine,
\\ which then proves what each one makes.

\\ PNG's chunks: a length that only data's bytes say, so it is not stored, and is bounded.
(defcodec png-chunk
  (length : u32-be (max 16777216))
  (kind : bytes 4)
  (data : bytes length)
  (crc : u32-be))

\\ A tag, a length and a value: a switch over codecs of a fixed and of a counted size.
(defcodec ping (seq : u32-be))
(defcodec blob (size : u16-be) (payload : bytes size))
(defcodec goodbye (code : u8 (min 1) (max 3)) (reason : s32-le))
(defcodec packet
  (tag : u8)
  (body : switch tag (1 ping) (2 blob) (3 goodbye))
  (check : u16-le))

\\ IPv4's header, whose options are as long as its header-length nibble says beyond 5 words.
(defcodec ipv4
  (version-ihl : u8 (where (fx= (shen-jit.shift-right version-ihl 4) 4)))
  (service : u8)
  (total-length : u16-be (where (fx>= total-length 20)))
  (identification : u16-be)
  (fragment : u16-be)
  (time-to-live : u8)
  (protocol : u8)
  (checksum : u16-be)
  (source : bytes 4)
  (destination : bytes 4)
  (options : bytes (fx* (fx- (shen-jit.bit-and version-ihl 15) 5) 4) (max 40)))

\\ Shen/JIT's own image, little-endian: its header, and the trailer that ends the executable.
(defcodec sjhi-header
  (magic : const "SJHI")
  (version : u32-le)
  (build : bytes 32)
  (word-size : u64-le)
  (symbol-words : u64-le)
  (program-words : u64-le)
  (heap-words : u64-le)
  (cell-entries : u64-le)
  (const-entries : u64-le)
  (global-entries : u64-le)
  (free-symbol : u64-le)
  (primitive-count : u64-le)
  (primitive-checksum : u64-le))

(defcodec sjhi-trailer
  (length : u64-le)
  (magic : const "SJHI-END"))

\\ Floats, a signed big-endian field, a counted repeat whose count is not stored, and a constant.
(defcodec point (x : f64-le) (y : f64-le) (z : s32-be))
(defcodec polyline
  (count : u16-be (max 1000))
  (points : repeat count point)
  (version : const u8 7))

\\ A repeat over a number of bytes, and a 64-bit word in network order.
(defcodec bundle
  (size : u32-le (max 65536))
  (items : repeat-bytes size packet)
  (stamp : u64-be))

\\ A length that two fields share, so that it is stored and a write tests both.
(defcodec pair-of
  (n : u8)
  (left : bytes n)
  (right : bytes n))
