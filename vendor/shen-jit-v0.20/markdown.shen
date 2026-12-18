\\ A line-oriented Markdown subset. parse returns blocks, with inline trees
\\ in headings, paragraphs and cells. Strings are text, never trusted HTML.
\\ All offsets are byte offsets. A missing delimiter has offset (size S).

\\ Blocks: [heading Level Inlines], [para Inlines], [pre Language Lines],
\\ [ul/ol Loose? Items] (each item is a block list), [table Header Align Rows].
\\ Cells are inline lists. Inlines: text, [em/strong Inlines], [code Text],
\\ [link Inlines URL] or [anchor Id Class]. No generic raw HTML.
\\
\\ For trusted sources with ATX headings, single backticks, star emphasis,
\\ inline links, dash or single-digit decimal lists with indented continuations,
\\ triple-backtick fences and pipe tables. No lazy continuations, reference
\\ links, entities, nested delimiters of the same kind or full GFM fallback.
\\ Unrecognised punctuation can remain literal. Not a Markdown validator.

(shen.x.namespace markdown
  (use shen-jit)
  (use bytes)
  (use buffer)
  (externals [heading para pre ul ol table em strong code link anchor default right])
  (export parse inlines plain size byte part drop starts? find split join replace trim until)

(define size
  S -> (shen-jit.bytes-length S))

(define byte
  S I -> (if (and (>= I 0) (< I (size S))) (shen-jit.u8 S I) -1))

(define part
  S I J -> (shen-jit.bytes->string S I (- J I)))

(define drop
  S I -> (part S I (size S)))

(define at?
  S I P -> (let End (+ I (size P))
             (and (<= End (size S)) (= (part S I End) P))))

(define starts?
  S P -> (at? S 0 P))

(define find
  _ _ "" -> (error "markdown: empty delimiter")
  S I P -> (let N (size S)
                J (bytes.find S I N (byte P 0))
             (if (or (= J N) (at? S J P)) J (find S (+ J 1) P))))

(define split
  _ "" -> (error "markdown: empty separator")
  S P -> (parts S P 0 []))

(define parts
  S P I Acc -> (let J (find S I P)
                    More [(part S I J) | Acc]
                 (if (= J (size S)) (reverse More)
                     (parts S P (+ J (size P)) More))))

(define join
  _ [] -> ""
  _ [S] -> S
  Sep [S | Ss] -> (let B (buffer.builder (joined-size Sep Ss (size S)))
                       _ (buffer.append-string! B S 0 (size S))
                       _ (add B Sep Ss)
                    (buffer.string (buffer.finish B))))

(define joined-size
  _ [] N -> N
  Sep [S | Ss] N -> (joined-size Sep Ss (+ N (size Sep) (size S))))

(define add
  _ _ [] -> true
  B Sep [S | Ss] -> (do (if (= Sep "") true (buffer.append-string! B Sep 0 (size Sep)))
                         (buffer.append-string! B S 0 (size S))
                         (add B Sep Ss)))

(define replace
  S P R -> (if (= (find S 0 P) (size S)) S
               (join R (split S P))))

(define indent
  S -> (bytes.span S 0 (size S) (bytes.class [9 10 13 32])))

(define trim-end
  S -> (bytes.span-back S 0 (size S) (bytes.class [9 10 13 32])))

(define trim
  S -> (let I (indent S)
         (if (= I (size S)) "" (part S I (trim-end S)))))

(define plain
  Nodes -> (join "" (map (function text) Nodes)))

(define text
  [code S] -> S
  [link Xs _] -> (plain Xs)
  [anchor _ _] -> ""
  [_ Xs] -> (plain Xs)
  S -> S)

(define inlines
  S -> (scan S 0 0 []))

(define flush
  _ I I Acc -> Acc
  S I J Acc -> [(part S I J) | Acc])

(define scan
  S Start I Acc ->
    (let C (byte S I)
      (cases (= C -1) (reverse (flush S Start I Acc))
             (element? C [96 42 91 60 33 126 92])
               (resume S Start I Acc (token S I C))
             true (scan S Start (+ I 1) Acc))))

(define resume
  S Start I Acc [] -> (scan S Start (+ I 1) Acc)
  S Start I Acc [Node Next] ->
    (scan S Next Next [Node | (flush S Start I Acc)]))

(define until
  S I P -> (let J (find S I P)
             (if (= J (size S)) (error "markdown: expected ~A in ~A" P S) J)))

\\ Width 0 closes a link label, 1 or 2 closes emphasis. Skip code and
\\ escapes in either context, and whole links inside emphasis. For stars
\\ allow one inner run of the other width, including adjacent closers.
(define closing
  S I Width Inner ->
    (let C (byte S I)
      (cases (= C -1) I
             (= C 92) (closing S (+ I (if (punct? (byte S (+ I 1))) 2 1)) Width Inner)
             (= C 96) (let J (find S (+ I 1) "`")
                         (closing S (if (= J (size S)) (+ I 1) (+ J 1)) Width Inner))
             (= Width 0) (cases (= C 93) I
                                (= C 91) (size S)
                                true (closing S (+ I 1) 0 0))
             (= C 91) (let End (closing S (+ I 1) 0 0)
                           Next (if (at? S End "](") (+ 1 (destination S (+ End 2) 0)) (+ I 1))
                         (closing S Next Width Inner))
             (= C 42) (stars S I Width Inner (if (at? S I "**") 2 1))
             true (closing S (+ I 1) Width Inner))))

(define stars
  S I Width Inner N ->
    (cases (and (> Inner 0) (>= N Inner) (not (= (byte S (- I 1)) 32)))
             (closing S (+ I Inner) Width 0)
           (and (= Width N) (not (= (byte S (- I 1)) 32))) I
           (and (not (= Width N)) (= Inner 0) (not (= (byte S (+ I N)) 32)))
             (closing S (+ I N) Width N)
           true (closing S (+ I N) Width Inner)))

(define destination
  S I Depth ->
    (let C (byte S I)
      (cases (= C -1) (error "markdown: unterminated link in ~A" S)
             (= C 40) (destination S (+ I 1) (+ Depth 1))
             (= C 41) (if (= Depth 0) I (destination S (+ I 1) (- Depth 1)))
             true (destination S (+ I 1) Depth))))

(define punct?
  B -> (or (and (>= B 33) (<= B 47)) (and (>= B 58) (<= B 64))
           (and (>= B 91) (<= B 96)) (and (>= B 123) (<= B 126))))

(define code-text
  S -> (part S 1 (- (size S) 1))
       where (and (starts? S " ") (= (byte S (- (size S) 1)) 32) (not (= (trim S) "")))
  S -> S)

(define token
  S I 96 -> (let A (+ I 1) J (find S A "`")
              (cases (= J (size S)) []
                     (= A J) (error "markdown: multiple backticks in ~A" S)
                     true [[code (code-text (part S A J))] (+ J 1)]))
  S I 42 -> (let N (if (and (at? S I "**") (not (at? S I "***"))) 2 1)
                 A (+ I N)
                 J (if (element? (byte S A) [32 9]) (size S) (closing S A N 0))
              (if (= J (size S)) []
                  [[(if (= N 2) strong em) (inlines (part S A J))] (+ J N)]))
  S I 91 -> (let A (+ I 1) J (closing S A 0 0)
              (if (at? S J "](")
                  (let K (destination S (+ J 2) 0)
                    [[link (inlines (part S A J)) (part S (+ J 2) K)] (+ K 1)])
                  []))
  S I 60 -> (read-anchor S (+ I 7)) where (at? S I "<a id=c#34;")
  S I 92 -> [(part S (+ I 1) (+ I 2)) (+ I 2)]
              where (punct? (byte S (+ I 1)))
  S I C -> (error "markdown: unsupported markup in ~A" S)
              where (or (at? S I "![") (at? S I "~~"))
  _ _ _ -> [])

\\ Only empty anchors with an optional class. Return attributes as data.
(define read-anchor
  S A -> (let J (until S A "c#34;")
              Id (part S A J)
              K (+ J 1)
              Has (at? S K " class=c#34;")
              End (if Has (until S (+ K 8) "c#34;") J)
              Class (if Has (part S (+ K 8) End) "")
           (if (at? S (+ End 1) "></a>")
               [[anchor Id Class] (+ End 6)]
               (error "markdown: unsupported anchor in ~A" S))))

(define parse
  S -> (blocks (split (replace S "c#13;c#10;" "c#10;") "c#10;") []))

(define marker
  S -> [ul 2] where (starts? S "- ")
  S -> [ol 3] where (and (<= 49 (byte S 0)) (<= (byte S 0) 57)
                          (at? S 1 ". "))
  _ -> [])

(define blank?
  S -> (= (indent S) (size S)))

(define heading-text
  S -> (let End (bytes.span-back S 0 (size S) (bytes.class ["#"]))
         (if (or (= End 0) (element? (byte S (- End 1)) [32 9]))
             (trim (part S 0 End)) S)))

(define unsupported?
  S -> (or (starts? S "> ") (starts? S "+ ") (starts? S "~~~")
           (= S "---") (starts? S "* ")
           (and (starts? S "[") (at? S (closing S 1 0 0) "]:"))))

(define blocks
  [] Acc -> (reverse Acc)
  [S | Rest] Acc -> (blocks Rest Acc) where (blank? S)
  [S | Rest] Acc -> (let Lang (trim (drop S 3))
                      (if (< (find Lang 0 "`") (size Lang)) (error "markdown: unsupported fence ~A" S)
                          (fence Lang Rest [] Acc)))
                    where (starts? S "```")
  [S | Rest] Acc -> (let N (find S 0 " ")
                      (if (or (> N 6) (= N (size S)) (not (= "" (replace (part S 0 N) "#" ""))))
                          (error "markdown: bad heading ~A" S)
                          (blocks Rest [[heading N (inlines (heading-text (trim (drop S (+ N 1)))))] | Acc])))
                    where (starts? S "#")
  [S D | Rest] Acc -> (rows Rest (cells S) (map (function align) (fields D)) [] Acc)
                    where (starts? S "|")
  [S | _] _ -> (error "markdown: ordered list must start at 1")
                    where (and (= (marker S) [ol 3]) (not (starts? S "1. ")))
  [S | Rest] Acc -> (start-item (marker S) S Rest [] false Acc)
                    where (not (= (marker S) []))
  [S | _] _ -> (error "markdown: unsupported block ~A" S)
                    where (or (unsupported? S) (starts? S "    ") (starts? S "|"))
  [S | Rest] Acc -> (paragraph Rest [(trim S)] Acc))

(define paragraph
  [S | Rest] Lines Acc -> (paragraph Rest [(trim S) | Lines] Acc)
    where (and (not (blank? S)) (not (unsupported? S)) (not (starts? S "- ")) (not (starts? S "1. "))
               (not (starts? S "#"))
               (not (starts? S "```")) (not (starts? S "|")))
  Rest Lines Acc -> (blocks Rest [[para (inlines (join " " (reverse Lines)))] | Acc]))

(define end-fence?
  S -> (and (starts? S "```") (= (trim S) "```")))

(define fence
  _ [] _ _ -> (error "markdown: unterminated fence")
  Lang [S | Rest] Lines Acc -> (blocks Rest [[pre Lang (reverse Lines)] | Acc])
    where (end-fence? S)
  Lang [S | Rest] Lines Acc -> (fence Lang Rest [S | Lines] Acc))

\\ Strip one item's indentation before parsing its blocks recursively.
\\ A blank between items or blocks makes every item in this list loose.
\\ Track the fence while stripping indentation so blank code lines do not
\\ loosen the list, even when the first block in an item is a fence or the
\\ fence is in a nested item, indented further.
(define start-item
  [Kind N] S Rest Items Loose Acc ->
    (let First (drop S N)
      (items [Kind N] Rest [First] Items Loose (starts? First "```") Acc)))

(define items
  [K N] [S | Rest] Lines Items Loose Fenced Acc ->
    (let Line (drop S N)
         Gap (and (not Fenced) (not (blank? Line)) (blank? (hd Lines)))
         Code (trim Line)
         Next (if Fenced (not (end-fence? Code)) (starts? Code "```"))
      (items [K N] Rest [Line | Lines] Items (or Loose Gap) Next Acc))
    where (>= (indent S) N)
  M [S | Rest] Lines Items Loose Fenced Acc ->
    (items M Rest ["" | Lines] Items Loose Fenced Acc) where (blank? S)
  M [S | Rest] Lines Items Loose _ Acc ->
    (start-item M S Rest [(blocks (reverse Lines) []) | Items] (or Loose (blank? (hd Lines))) Acc)
    where (= (marker S) M)
  [Kind _] Rest Lines Items Loose _ Acc ->
    (blocks Rest [[Kind Loose (reverse [(blocks (reverse Lines) []) | Items])] | Acc]))

(define fields
  S -> (let N (trim-end S)
         (if (and (> N 1) (starts? S "|") (= (byte S (- N 1)) 124))
             (columns S 1 1 (- N 1) [])
             (error "markdown: expected pipe table row, got ~A" S))))

(define columns
  S A I End Acc ->
    (let J (bytes.find S I End 124)
      (if (= (byte S (- J 1)) 92)
          (if (= J End) (error "markdown: missing final pipe") (columns S A (+ J 1) End Acc))
          (let Cell (trim (replace (part S A J) "c#92;|" "|"))
            (if (= J End) (reverse [Cell | Acc])
                (columns S (+ J 1) (+ J 1) End [Cell | Acc]))))))

(define align
  S -> (let N (bytes.span S 0 (size S) (bytes.class ["-"]))
         (cases (and (> N 0) (= N (size S))) default
                (and (> N 0) (= (drop S N) ":")) right
                true (error "markdown: unsupported alignment ~A" S))))

(define cells
  S -> (map (function inlines) (fields S)))

(define rows
  [S | Rest] H A Rows Acc ->
    (let R (fit (length H) (cells S) S)
      (if (= (length H) (length R)) (rows Rest H A [R | Rows] Acc)
          (error "markdown: wrong cell count in ~A" S))) where (starts? S "|")
  Rest H A Rows Acc ->
    (if (= (length H) (length A)) (blocks Rest [[table H A (reverse Rows)] | Acc])
        (error "markdown: wrong alignment count")))

\\ GFM discards excess cells, even after an unescaped pipe in a code span.
(define fit
  0 [] _ -> []
  0 _ S -> (do (output "markdown: ignoring extra table cells in ~A~%" S) [])
  _ [] _ -> []
  N [X | Xs] S -> [X | (fit (- N 1) Xs S)])

)
