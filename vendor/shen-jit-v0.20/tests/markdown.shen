\\ Exercise the public parser without the guide or a filesystem adapter.
(shen.x.namespace markdown-test
  (use markdown)
  (externals [heading para pre ul ol table em strong code link anchor default right])

(define check
  Got Got -> true
  Expected Got -> (error "markdown: expected ~S, got ~S" Expected Got))

(check [[heading 2 ["A " [code "b"]]] [para [[strong ["C"]] " " [link ["D"] "page.md"]]]]
       (markdown.parse "## A `b`c#13;c#10;c#13;c#10;**C** [D](page.md)"))

(check "a b c" (markdown.plain (markdown.inlines "a *b* [`c`](page.md)")))

(check [[ul false [[[para ["first"]] [ul false [[[para ["inner"]]]]]]
                   [[para ["second"]]]]]]
       (markdown.parse "- first
  - inner
- second"))

(check [[ul true [[[para ["one"]] [pre "sh" ["# literal" "" "end"]]]
                  [[para ["two"]]]]]]
       (markdown.parse "- one

  ```sh
  # literal

  end
  ```

- two"))

\\ A fence in a nested item keeps its blank lines from the outer list too.
(check [[ul false [[[para ["one"]] [ul false [[[para ["inner"]] [pre "" ["a" "" "b"]]]]]]
                   [[para ["two"]]]]]]
       (markdown.parse "- one
  - inner
    ```
    a

    b
    ```
- two"))

(check -1 (markdown.byte "abc" -1))

(check [[table [["Name"] ["Value"]] [default right] [[[[code "x|y"]] ["2"]]]]]
       (markdown.parse "| Name | Value |
| --- | ---: |
| `xc#92;|y` | 2 |"))

(check [[para ["<script>alert(1)</script>"]]]
       (markdown.parse "<script>alert(1)</script>"))

(check [[link ["see " [code "]"] " here"] "https://example.org/(v1)"]]
       (markdown.inlines "[see `]` here](https://example.org/(v1))"))

(check [[strong ["before " [em ["inner"]] " " [code "**"]]]]
       (markdown.inlines "**before *inner* `**`**"))

(check [[code " padded "] " " [code "   "]]
       (markdown.inlines "`  padded  ` `   `"))

(check [[heading 2 ["Title"]] [para ["first"]] [para ["second"]]]
       (markdown.parse "##  Title  ##c#10;firstc#10;  c#10;second"))

\\ A joined text has no fixed size limit: this one is 16 MiB and two bytes.
(define doubled
  0 S -> S
  N S -> (doubled (- N 1) (markdown.join "" [S S])))

(check 16777218 (markdown.size (markdown.join "-" [(doubled 24 "x") "y"])))

)
