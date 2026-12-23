# Turns release notes into a Bot API sendRichMessage payload.
#
# Input (raw, -R -s): either an annotated tag's message, or a whole Keep a
# Changelog file, depending on --arg mode.
# Arguments: --arg mode (tag | changelog) --arg chat_id --arg tag
#            --arg version --arg minor --arg subject --arg repo_url
#            --arg project_name --arg install_title --arg install_command
#            --arg install_language --argjson buttons (see the buttons input)
#            --arg banner_url (empty: no banner) --arg footer (empty: none)
#            --arg notes_url (where the full notes are, linked when they are cut)
# Optional: --arg fold (always | auto | never), --arg message_thread_id,
#           --arg disable_notification true, --arg protect_content true,
#           --arg output plain (the plain-text fallback instead),
#           --arg changelog_path (what relative links in a changelog start from)
#
# Needs Bot API 10.3 or later: blocks came in 10.2, the buttons block in 10.3.
# Folded sections are `details` blocks, which the 10.5 change to expandable
# quotations (text replaced by blocks) does not touch.
#
# The notes travel as plain JSON strings inside explicit blocks, never as
# Markdown or HTML, so nothing in them can be parsed as formatting or markup
# and there is nothing to escape. The notes' own Markdown is read here, into
# typed blocks and RichText pieces: still structured data, still no parse
# mode.

# For each line, whether it opens a fenced code block ("open"), sits in one or
# closes it ("in"), or neither (false).
def fenced:
  reduce .[] as $l ({open: null, out: []};
    if .open == null then
      ([$l | capture("^ *(?<f>`{3,}|~{3,})")] | first) as $m
      | if $m then .open = $m.f | .out += ["open"] else .out += [false] end
    else
      .open as $o
      | .out += ["in"]
      | if ($l | test("^ *" + $o[0:1] + "{\($o | length),} *$")) then .open = null else . end
    end)
  | .out;

# Link reference definitions ("[1.0.0]: https://…", at the foot of a changelog)
# are invisible in Markdown, so they are dropped from the notes. "[core]: fixes"
# is not a link definition and stays.
def is_link_def:
  test("^ {0,3}\\[[^\\]]+\\]: *<?(?:[a-z][a-z0-9+.-]*:|/|#|\\.)\\S*>?(?: +(?:\"[^\"]*\"|'[^']*'|\\([^)]*\\)))? *$"; "i");

# Lines without the <!-- comments --> that start one, over as many lines as they
# take. One inside fenced code stays, as does one that is never closed: it would
# take the rest of the notes with it.
def drop_comments:
  . as $a
  | (last(range(length) | select($a[.] | contains("-->"))) // -1) as $last
  | reduce range(length) as $i ({fence: null, comment: false, out: []};
      $a[$i] as $l
      | if .comment then
          if ($l | contains("-->")) then
            .comment = false
            | ($l | sub("^.*?-->"; "")) as $rest
            | if ($rest | test("\\S")) then .out += [$rest] else . end
          else . end
        elif .fence != null then
          .fence as $f
          | .out += [$l]
          | if ($l | test("^ *" + $f[0:1] + "{\($f | length),} *$")) then .fence = null else . end
        elif $l | test("^ *<!--.*--> *$") then .
        elif $i < $last and ($l | test("^ *<!--") and (contains("-->") | not)) then .comment = true
        else
          .out += [$l]
          | .fence = (([$l | capture("^ *(?<f>`{3,}|~{3,})")] | first // {}).f)
        end)
  | .out;

# The notes as every reading below takes them: Unix line endings, no comments.
split("\r\n") | join("\n") | split("\n") | drop_comments

# Where each [name]: https://… definition points, by lower-case name; the first
# of two wins. Read from the whole file, as a changelog keeps them at its foot,
# outside the version's own section.
| ((. as $a | fenced as $in
    | reduce (range(length) | select($in[.] | not) | $a[.] | select(is_link_def)
              | capture("^ *\\[(?<name>[^\\]]+)\\]: *<?(?<url>[^\\s>]+)")
              | select(.url | test("^https?://"; "i") or (test("^(?:[a-z][a-z0-9+.-]*:|//)"; "i") | not))) as $d
        ({}; ($d.name | ascii_downcase) as $k | if has($k) then . else .[$k] = $d.url end))) as $refs
# The names as a pattern, so that only a defined one is ever taken for a link.
| ($refs | keys | sort_by(-length) | map(gsub("(?<c>[\\\\.\\[\\](){}*+?^$|#-])"; "\\\(.c)")) | join("|")
   | if . == "" then "(?!)" else . end) as $ref_names
| join("\n")
|

# A link's target as an absolute URL. A relative one is a file at the tag, found
# from the changelog's own folder, or from the root for a tag's notes; "/x" is
# from the root and "#x" a heading of the notes, all as GitHub reads them.
def absolute:
  if test("^https?://"; "i") then .
  elif startswith("#") then $notes_url + .
  else
    capture("^(?<path>[^?#]*)(?<rest>.*)$") as $u
    | (if $mode == "changelog" and ($u.path | startswith("/") | not)
       then ($ARGS.named.changelog_path // "") | split("/")[:-1] else [] end) as $folder
    | reduce ($folder + ($u.path | split("/")))[] as $part (["blob", $tag];
        if $part == "" or $part == "." then . elif $part == ".." then .[:-1] else . + [$part] end)
    | "\($repo_url)/\(join("/"))\($u.rest)"
  end;

# {version}, {minor}, {tag} and {repo_url} in a caller-supplied string.
def subst:
  gsub("\\{version\\}"; $version)
  | gsub("\\{minor\\}"; $minor)
  | gsub("\\{tag\\}"; $tag)
  | gsub("\\{repo_url\\}"; $repo_url);

# Splits a line of notes into RichText, reading the inline Markdown that
# changelogs use: `code`, [text](url), [text][name], <https://…>, bare https://
# URLs, **bold** or __bold__, *italic* or _italic_, ***both***,
# ~~strikethrough~~, and \-escaped punctuation, which stays literal. An image
# becomes a link to it, as only a block can show one. The rest stays plain, and a line with none
# of it stays a bare string. Italic and __bold__ follow CommonMark's rule: no
# space just inside the marks and no word character just outside, so 2 * 3,
# *.js and snake_case stay literal. Styles nest (bold may hold italic or a
# link), but code cannot sit inside them in Telegram, so a code span within
# the marks is left beside the styled pieces around it.
def rich:
  def wrapped($style):
    def is_code: type == "object" and .type == "code";
    if is_code then .
    elif type == "array" and any(.[]; is_code) then
      .[] | if is_code then . else {type: $style, text: .} end
    else {type: $style, text: .} end;
  def styled($style): rich | wrapped($style);
  # A code span between spaces, as `` `x` `` needs, loses one on each side.
  def code_text: if test("^ .*\\S.* $") then .[1:-1] else . end;
  # The text of a link: an image inside it (a badge) leaves its description.
  def link_label:
    gsub("!\\[(?<alt>[^\\]]*)\\]\\([^)]*\\)"; .alt) | if test("\\S") then . else "image" end;
  # A link's target, with parentheses in pairs, and its optional title.
  "(?:[^()\\s<>]|\\([^()\\s]*\\))+" as $target
  | "(?:https?://|(?![A-Za-z][A-Za-z0-9+.-]*:|//))" as $scheme
  | "(?: +(?:\"[^\"]*\"|'[^']*'))?" as $title
  | "(?:[^\\[\\]]|\\[[^\\[\\]]*\\])+" as $label
  |
  # Adjacent plain pieces (an escape and the text around it) become one.
  def merged:
    reduce .[] as $p ([];
      if ($p | type) == "string" and (.[-1] | type) == "string"
      then .[:-1] + [.[-1] + $p] else . + [$p] end)
    | if length == 1 and (.[0] | type) == "string" then .[0] else . end;
  . as $s
  | [match(
      "\\\\(?<esc>[!-/:-@\\[-`{-~])"
      + "|(?<!`)(?<ticks>`+)(?!`)(?<code>.+?)(?<!`)\\k<ticks>(?!`)"
      + "|!\\[(?<alt>[^\\]]*)\\]\\((?<image_url>\($scheme)\($target))\($title)\\)"
      + "|\\[(?<link_text>\($label))\\]\\((?<link_url>\($scheme)\($target))\($title)\\)"
      + "|\\[(?<ref_text>\($label))\\]\\[(?<ref>(?i:\($ref_names)))\\]"
      + "|\\[(?<ref_only>(?i:\($ref_names)))\\](?:\\[\\])?"
      + "|<(?<autolink>https?://[^>\\s]+)>"
      + "|\\*\\*\\*(?<both>(?=\\S)[^*]+(?<=\\S))\\*\\*\\*"
      + "|(?<![\\w_])___(?<both_>(?=\\S)[^_]+(?<=\\S))___(?![\\w_])"
      + "|\\*\\*(?<bold>(?=\\S).+?(?<=\\S))\\*\\*"
      + "|(?<![\\w_])__(?<bold_>(?=\\S).+?(?<=\\S))__(?![\\w_])"
      + "|~~(?<strike>(?=\\S).+?(?<=\\S))~~"
      + "|(?<![\\w*])\\*(?<italic>[^\\s*](?:[^*]*[^\\s*])?)\\*(?![\\w*])"
      + "|(?<![\\w_])_(?<italic_>[^\\s_](?:[^_]*[^\\s_])?)_(?![\\w_])"
      + "|(?<![\\w/])(?<bare>https?://(?:[^\\s<>()\\[\\]]|\\([^\\s<>()\\[\\]]*\\))*(?:[^\\s<>()\\[\\].,;:!?'\"]|\\([^\\s<>()\\[\\]]*\\)))";
      "g")] as $m
  | if ($m | length) == 0 then $s
    else
      reduce $m[] as $x ({pos: 0, out: []};
        (reduce $x.captures[] as $g ({};
           if $g.name != null and $g.string != null then .[$g.name] = $g.string
           else . end)) as $c
        | .out += (if $x.offset > .pos then [$s[.pos:$x.offset]] else [] end)
        | .out += (if $c.esc then [$c.esc]
                   elif $c.code then [{type: "code", text: ($c.code | code_text)}]
                   elif $c.image_url then [{type: "url", text: ($c.alt // "" | if . == "" then "image" else . end),
                                             url: ($c.image_url | absolute)}]
                   elif $c.link_url then [{type: "url", text: ($c.link_text | link_label), url: ($c.link_url | absolute)}]
                   elif $c.ref then [{type: "url", text: ($c.ref_text | link_label), url: ($refs[$c.ref | ascii_downcase] | absolute)}]
                   elif $c.ref_only then [{type: "url", text: $c.ref_only, url: ($refs[$c.ref_only | ascii_downcase] | absolute)}]
                   elif $c.autolink then [{type: "url", text: $c.autolink, url: $c.autolink}]
                   elif $c.bare then [{type: "url", text: $c.bare, url: $c.bare}]
                   elif $c.both // $c.both_ then [$c.both // $c.both_ | [styled("italic")] | .[] | wrapped("bold")]
                   elif $c.bold then [$c.bold | styled("bold")]
                   elif $c.bold_ then [$c.bold_ | styled("bold")]
                   elif $c.strike then [$c.strike | styled("strikethrough")]
                   elif $c.italic then [$c.italic | styled("italic")]
                   else [$c.italic_ | styled("italic")] end)
        | .pos = $x.offset + $x.length)
      | .out + (if .pos < ($s | length) then [$s[.pos:]] else [] end)
      | merged
    end;

# Joins wrapped lines back into one, as the tag message wraps at ~78 columns
# and a changelog bullet continues on indented lines.
def unwrap: map(sub("^\\s+"; "")) | join(" ");

# A section title gets an emoji matching what it holds; anything unrecognised
# still gets one, so every section reads the same. Covers the tag notes'
# usual titles and every Keep a Changelog one. Whole words only: "Address book"
# adds nothing and "Prefixes" fixes nothing.
def section_emoji:
  ascii_downcase as $t
  | if ($t | test("\\b(?:(?:bug|hot)[ -]?)?fix(?:e[sd]|ing)?\\b|\\bbugs?\\b")) then "🐛"
    elif ($t | test("\\b(?:feat(?:ure)?s?|new|add(?:s|ed|ing|itions?)?)\\b")) then "✨"
    elif ($t | test("\\b(?:secur|cves?\\b|advisor)")) then "🔒"
    elif ($t | test("\\b(?:break|upgrad|migrat|deprecat)")) then "⚠️"
    elif ($t | test("\\bchang")) then "🔄"
    elif ($t | test("\\bremov")) then "🗑️"
    elif ($t | test("\\bdepend")) then "📦"
    else "📝" end;

# A title that starts with an emoji of its own keeps that one.
def titled: if test("^\\s*[\\p{So}\\x{1F000}-\\x{1FAFF}]") then . else "\(section_emoji) \(.)" end;

# --- Reading the notes into blocks ------------------------------------------
#
# The notes are read line by line, the way Markdown is, so a section keeps its
# structure: paragraphs, lists nested by indentation (an item may hold several
# paragraphs, code and sub-lists), ``` fenced code, #### sub-headings, > quotes,
# tables, --- rules and - [x] task checkboxes. Anything else is a paragraph.

def nbsp: " ";
def blank: test("^\\s*$");
def indent: capture("^(?<i> *)").i | length;
def is_rule: test("^ {0,3}(?:(?:- *){3,}|(?:\\* *){3,}|(?:_ *){3,})$");
def item_re: "^(?<indent> *)(?<marker>(?:[-*+]|(?<number>\\d+)[.)]) +)(?<text>\\S.*)$";
def is_item: test("^ *(?:[-*+]|\\d+[.)]) +\\S") and (is_rule | not);
def table_rule: test("^ *\\|? *:?-+:? *(?:\\| *:?-+:? *)*\\|? *$") and test("-");
# A line that starts a block of its own, and so cannot carry on a paragraph.
def starts_block: test("^ *(?:#{1,6}(?: |$)|>|```|~~~)") or is_rule;

# The cells of a table row, its outer pipes dropped; \| stays inside a cell.
def table_cells:
  sub("^ *\\|"; "") | sub("\\| *$"; "")
  | [splits("(?<!\\\\)\\|")] | map(sub("^\\s+"; "") | sub("\\s+$"; ""));

# Text set in bold, as a section title is. Code cannot sit inside bold in
# Telegram, so a code span stays beside the bold pieces around it.
def bolded:
  rich
  | if type == "array" then map(if type == "object" and .type == "code" then . else {type: "bold", text: .} end)
    else {type: "bold", text: .} end;

# Lines to blocks. $top is the outermost level of the notes, where a lone short
# line is a heading rather than a paragraph.
def blocks($top):
  if length == 0 then []
  elif .[0] | blank then .[1:] | blocks($top)

  # ``` or ~~~ fenced code, kept exactly as written; an unclosed fence runs to
  # the end.
  elif .[0] | test("^ *(?:```|~~~)") then
    (.[0] | capture("^(?<indent> *)(?<fence>`{3,}|~{3,}) *(?<lang>[^\\s`]*)")) as $f
    | . as $a
    | ("^ *" + $f.fence[0:1] + "{\($f.fence | length),} *$") as $close
    | (first(range(1; length) | select($a[.] | test($close))) // length) as $end
    | ($a[1:$end] | map(sub("^ {0,\($f.indent | length)}"; "")) | join("\n")) as $code
    | (if ($code | test("\\S")) then
         [{type: "pre", text: $code} + (if $f.lang == "" then {} else {language: $f.lang} end)]
       else [] end)
      + ($a[$end + 1:] | blocks($top))

  elif .[0] | is_rule then [{type: "divider"}] + (.[1:] | blocks($top))

  # A heading; a closing run of #s goes, a # that ends a word (C#) stays.
  elif .[0] | test("^ *#{1,6}(?: |$)") then
    (.[0] | capture("^ *(?<h>#{1,6})(?<t>.*)$")) as $h
    | ($h.t | sub("^ +"; "") | sub("(?:^| +)#+ *$"; "") | sub(" +$"; "")) as $t
    | (if $t == "" then [] else [{type: "heading", size: ([$h.h | length, 3] | max), text: ($t | rich)}] end)
      + (.[1:] | blocks($top))

  elif .[0] | test("^ *>") then
    . as $a
    | (first(range(length) | select($a[.] | test("^ *>") | not)) // length) as $end
    | ($a[:$end] | map(sub("^ *> ?"; "")) | blocks(false)) as $inner
    | (if ($inner | length) == 0 then [] else [{type: "blockquote", blocks: $inner}] end)
      + ($a[$end:] | blocks($top))

  # A table: a row of pipes, then a |---|:---:| rule. Short rows are filled out
  # to the widest one. Telegram takes up to 20 columns; a wider table stays as
  # it was written, in a code block.
  elif (.[0] | test("^ *\\|")) and length > 1 and (.[1] | table_rule) then
    . as $a
    | (first(range(2; length) | select($a[.] | test("^ *\\|") | not)) // length) as $end
    | ($a[1] | table_cells | map(if test("^:-+:$") then "center" elif test("-:$") then "right"
                                  elif test("^:") then "left" else null end)) as $align
    | ([$a[0]] + $a[2:$end] | map(table_cells)) as $rows
    | ($rows | map(length) | max) as $width
    | (if $width > 20 then
         [{type: "pre", text: ($a[:$end] | map(sub("^ +"; "")) | join("\n"))}]
       else
         [{type: "table", is_bordered: true,
           cells: [$rows | to_entries[] | .key as $r
                   | [.value + [range($width - (.value | length)) | ""] | to_entries[]
                      | {text: (if .value == "" then nbsp else .value | rich end)}
                        + (if $r == 0 then {is_header: true} else {} end)
                        + (if $align[.key] then {align: $align[.key]} else {} end)]]}]
       end)
      + ($a[$end:] | blocks($top))

  # A list: items at one indentation, each owning what is indented under it
  # (wrapped lines, more paragraphs, code, sub-lists) and the lines that carry
  # straight on from it. A line back at the list's own indentation after a
  # blank line ends it.
  elif .[0] | is_item then
    (.[0] | indent) as $b
    | . as $a
    | (first(range(1; length) | . as $j | select(
         ($a[$j] | blank | not)
         and ((($a[$j] | (is_item and indent <= $b + 1) or indent > $b)
               or (($a[$j - 1] | blank | not) and ($a[$j] | starts_block | not)))
              | not))) // length) as $end
    | $a[:$end] as $l
    | [range($l | length) | select($l[.] | is_item and indent <= $b + 1)] as $starts
    | [range($starts | length) as $k
       | $l[$starts[$k]:($starts[$k + 1] // ($l | length))] as $it
       | ($it[0] | capture(item_re)) as $m
       | (($m.indent | length) + ($m.marker | length)) as $w
       | ([$m.text | capture("^\\[(?<c>[ xX])\\] +(?<t>.*)$")] | first) as $box
       | ([$box.t // $m.text] + ($it[1:] | map(sub("^ {0,\($w)}"; ""))) | blocks(false)) as $inner
       | {blocks: (if ($inner | length) == 0 then [{type: "paragraph", text: nbsp}] else $inner end)}
         + (if $box == null then {} else {has_checkbox: true} end)
         + (if $box != null and $box.c != " " then {is_checked: true} else {} end)
         + (if $m.number == null then {} else {value: ($m.number | tonumber), type: "1"} end)]
    | [{type: "list", items: .}] + ($a[$end:] | blocks($top))

  # A paragraph runs to a blank line or the start of another block; wrapped lines
  # are joined back into one.
  else
    . as $a
    | (first(range(1; length) | select($a[.] | blank or starts_block or is_item)) // length) as $end
    | ($a[:$end] | map(sub("^\\s+"; ""))) as $p
    | (if $top and ($p | length) == 1 and ($p[0] | length) <= 40 and ($p[0] | test("[.:]$") | not)
       then {type: "heading", size: 3, text: ($p[0] | titled | rich)}
       else {type: "paragraph", text: ($p | unwrap | rich)} end)
      as $block
    | [$block] + ($a[$end:] | blocks($top))
  end;

# Telegram allows 16 levels of nested blocks and formatting. Each list level
# takes two (the list and its item) and a quote one, so from the fifth level
# down nothing nests any more: deeper items sit beside the fifth level's, and
# deeper quotes keep their text without the quote.
def flat_items:
  . as $item
  | [$item | .blocks |= (map(select(.type != "list"))
                         | if length == 0 then [{type: "paragraph", text: nbsp}] else . end)]
    + [$item.blocks[] | select(.type == "list") | .items[] | flat_items[]];
def cap($level):
  map(if .type == "list" then
        if $level >= 5 then .items |= [.[] | (.blocks |= cap($level)) | flat_items[]]
        else .items |= map(.blocks |= cap($level + 1)) end
      elif .type == "blockquote" then
        if $level >= 5 then .blocks | cap($level) | .[]
        else .blocks |= cap($level + 1) end
      elif .type == "details" then .blocks |= cap($level)
      else . end);

# A rule at the end of a section (the --- a changelog puts between versions,
# say) separates nothing.
def trim_rules: until(length == 0 or .[-1].type != "divider"; .[:-1]);

# The notes as segments: what sits at the top, sections and upgrade notes.
#
# In a changelog a section is a "### Fixed" heading and everything up to the next
# one. In a tag message it is a short title line (no full stop or colon) after a
# blank line whose next line, blank lines aside, is a list item; it runs to the
# next title, or to a line back at the margin after a blank line that is not an
# item, which is top-level text again. An "Upgrade note:" (or Breaking, or
# Migration) paragraph is a note of its own, folded like a section. Nothing in a
# fenced code block opens or closes any of them.
def is_title_line:
  test("^\\S") and length <= 40 and (test("[.:]$") | not) and (is_item | not)
  and (test("^(?:#|>|```|~~~|\\|)") | not) and (is_rule | not);
def segments:
  fenced as $in
  | [to_entries[]
     | if $in[.key] == "in" then {l: .value, code: true}
       elif .value | is_link_def then empty
       else {l: (.value | gsub("\t"; "    ") | sub("\\s+$"; "")), code: false} end] as $a
  | reduce range($a | length) as $i ({segs: [{kind: "top", lines: []}]};
      $a[$i].l as $l
      | ($i == 0 or ($a[$i - 1].l | blank)) as $after_blank
      | .segs[-1].kind as $kind
      | if $a[$i].code then .segs |= (.[:-1] + [.[-1] | .lines += [$l]])
        elif $mode == "changelog" and ($l | test("^###\\s")) then
          .segs += [{kind: "section", title: ($l | sub("^###\\s+"; "")), lines: []}]
        elif $mode == "tag" and $after_blank and ($l | is_title_line)
             and ((first($a[$i + 1:][] | select(.l | blank | not)) // {l: ""}).l | is_item and indent <= 3) then
          .segs += [{kind: "section", title: $l, lines: []}]
        elif $after_blank and ($mode == "tag" or $kind != "section")
             and ($l | test("^(?:upgrade|breaking|migration) note:\\s*\\S"; "i")) then
          ($l | capture("^(?<title>[^:]+):\\s*(?<rest>.*)$")) as $m
          | .segs += [{kind: "note", title: $m.title,
                       lines: [($m.rest[0:1] | ascii_upcase) + $m.rest[1:]]}]
        elif $after_blank and ($l | blank | not)
             and ($kind == "note"
                  or ($mode == "tag" and $kind == "section" and ($l | test("^\\S")) and ($l | is_item | not))) then
          .segs += [{kind: "top", lines: [$l]}]
        else .segs |= (.[:-1] + [.[-1] | .lines += [$l]]) end)
  | .segs;

def fold_mode: $ARGS.named.fold // "always";

# Sections fold under a bold title with an emoji. fold=never leaves them all
# open, fold=auto opens the ones that are only a short list (three items or
# fewer), and fold=always, the default, folds every one.
def opened($inner):
  if fold_mode == "never"
     or (fold_mode == "auto" and ($inner | length) == 1 and $inner[0].type == "list"
         and ([$inner[0] | .. | objects | .items? | arrays | .[]] | length) <= 3)
  then {is_open: true} else {} end;
def segment_blocks:
  if .kind == "top" then .lines | blocks(true) | trim_rules
  else
    (.lines | blocks(false) | trim_rules) as $inner
    | (if .kind == "note" then "⚠️ \(.title)" else (.title | titled) end) as $title
    | if ($inner | length) == 0 then [{type: "heading", size: 3, text: ($title | rich)}]
      else [{type: "details", summary: ($title | bolded), blocks: $inner} + opened($inner)] end
  end;

def notes_blocks: split("\n") | segments | map(segment_blocks) | add // [] | cap(1) | trim_rules;

# The section of a Keep a Changelog file for this version: the lines after its
# "## [X.Y.Z] — date" heading up to the next "## " outside a code block. Returns
# {date, body}, or null when the version has no section.
def changelog_section:
  split("\n") as $lines
  | ($lines | fenced) as $in
  | ("^##\\s+\\[?v?" + ($version | gsub("\\."; "\\.")) + "\\]?(\\s|$)") as $heading
  | (first(range($lines | length) | select(($in[.] | not) and ($lines[.] | test($heading)))) // null) as $at
  | if $at == null then null
    else
      ((first(range($at + 1; $lines | length) | select(($in[.] | not) and ($lines[.] | test("^## "))))
        // ($lines | length)) as $end
       | $lines[$at + 1:$end]) as $section
      | {date: (($lines[$at] | capture("(?<d>\\d{4}-\\d{2}-\\d{2})").d) // ""),
         body: ($section | join("\n"))}
    end;

# The notes cut to at most $cap characters: at the start of a list item, a
# heading or a blank line when one is close to the cap, so no item is left half
# written; otherwise at the end of a line, or failing that of a word.
def cut($cap):
  if length <= $cap then .
  else
    .[0:$cap] as $s
    | ([$s | match("\n(?=\\s*(?:[-*+]|\\d+[.)])\\s|#|\\s*\n)"; "g").offset] | last // 0) as $item
    | ($s | rindex("\n") // 0) as $line
    | ($s | sub("\\S*$"; "") | length) as $word
    | $s[0:(if $item >= $cap * 0.8 then $item
            elif $line >= $cap * 0.8 then $line
            elif $word > 0 then $word
            else $cap end)]
  end;

# Every block Telegram counts towards its limit of 500: blocks at any depth,
# list items and table rows.
def block_count:
  [.. | objects | (.blocks?, .items?, .cells?) | arrays | .[]] | length;

# What goes around the message itself: the chat, and the optional topic,
# silent delivery and forwarding protection.
def envelope:
  {chat_id: $chat_id}
  + (if ($ARGS.named.message_thread_id // "") == "" then {}
     else {message_thread_id: ($ARGS.named.message_thread_id | tonumber)} end)
  + (if $ARGS.named.disable_notification == "true" then {disable_notification: true} else {} end)
  + (if $ARGS.named.protect_content == "true" then {protect_content: true} else {} end);

# Buttons in rows: a nested array is a row of its own, and the buttons
# around them fill rows of up to 8, Telegram's limit for one row.
def button_rows:
  reduce .[] as $b ({rows: [], open: false};
    if ($b | type) == "array" then .rows += [$b] | .open = false
    elif .open and (.rows[-1] | length) < 8 then .rows |= (.[:-1] + [.[-1] + [$b]])
    else .rows += [[$b]] | .open = true end)
  | .rows;
def button:
  {text: (.text | subst)}
  + (if .url then {url: (.url | subst)} else {copy_text: {text: (.copy_text | subst)}} end)
  + (if .style then {style: .style} else {} end);

# The whole message, with the notes cut at $cap characters.
def message($cap):
  (if $mode == "changelog" then
     (changelog_section // {date: "", body: ""})
   else
     {date: "", body: .}
   end) as $notes
  | ($notes.body | cut($cap) | sub("\\s+$"; "")) as $body
  | (($notes.body | length) > $cap) as $was_cut
  | (if $mode == "changelog" then
       (if $notes.date == "" then null else "📅 " end)
     else "✨ " end) as $sub_icon
  | (if $mode == "changelog" then $notes.date else $subject end) as $sub_text
  | envelope + {
      rich_message: {
        skip_entity_detection: true,
        blocks: (
          (if $banner_url == "" then []
           else [{type: "photo", photo: {type: "photo", media: $banner_url}}] end)
          + [{type: "heading", size: 1,
              text: ["🚀 \($project_name) ", {type: "bold", text: $version}]}]
          + (if $sub_text == "" then []
             else [
               # Blocks carry no spacing of their own; a line holding only a
               # non-breaking space sets the version apart from its subtitle.
               {type: "paragraph", text: " "},
               {type: "paragraph", text: [$sub_icon, {type: "italic", text: $sub_text}]}
             ] end)
          + ($body | notes_blocks)
          + (if $was_cut then [
               {type: "paragraph",
                text: {type: "italic",
                       text: ["… ", {type: "url", text: "the full notes", url: $notes_url}]}}]
             else [] end)
          + [{type: "divider"}]
          + (if $install_command == "" then []
             else [
               # A code block rather than inline code: Telegram gives it a copy
               # button, and the whole command is what people paste.
               {type: "paragraph", text: {type: "bold", text: $install_title}},
               {type: "pre", language: $install_language, text: ($install_command | subst)}
             ] end)
          + ($buttons | button_rows | map({type: "buttons", align: "center", buttons: map(button)}))
          + (if $footer == "" then []
             else [{type: "footer", text: ($footer | subst)}] end)
        )
      }
    };

# Rich messages take up to 32768 characters of text and 500 blocks. Counting
# the whole JSON keeps well inside the first, and a long list of short items
# reaches the second first, so a runaway changelog is cut (by a quarter at a
# time) until both fit: the announcement is never lost, and it ends with a
# link to the full notes.
def fit($cap):
  message($cap) as $m
  | if (($m | tostring | length) <= 32000 and ($m.rich_message | block_count) <= 500)
       or $cap < 500 then $m
    else fit($cap * 3 / 4 | floor) end;

# The fallback when Telegram refuses the rich message: a plain sendMessage,
# no parse mode, with the title, the install command and a link to the notes,
# and the buttons as an inline keyboard.
def plain_message:
  (if $mode == "changelog" then ((changelog_section // {}).date // "") else "" end) as $date
  | ((["🚀 \($project_name) \($version)"]
      + (if $mode == "changelog" then (if $date == "" then [] else ["📅 \($date)"] end)
         else ["✨ \($subject)"] end)
      + (if $install_command == "" then []
         else ["", $install_title, ($install_command | subst)] end)
      + ["", "📝 \($notes_url)"]
      + (if $footer == "" then [] else ["", ($footer | subst)] end))
     | join("\n") | .[0:4096]) as $text
  | envelope
    + {text: $text, link_preview_options: {is_disabled: true}}
    + (if ($buttons | length) == 0 then {}
       else {reply_markup: {inline_keyboard: ($buttons | button_rows | map(map(button)))}} end);

if ($ARGS.named.output // "rich") == "plain" then plain_message else fit(30000) end
