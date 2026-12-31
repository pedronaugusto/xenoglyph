# Architecture

xenoglyph is Unicode text for Zig: segmentation, line breaking, bidirectional text, normalization, case, width,
collation, IDNA and UTS #39 security, and the WHATWG legacy encodings. The README's Design section says what each
part does; this page holds how it is built and why. Change it with the code.

## Package rules

- Nothing allocates and nothing holds global state: a call that needs room takes the caller's buffers (bidi's
  `Buffers`, security's skeleton buffers), and output goes to a `std.Io.Writer`.
- Every call builds for wasm32-freestanding.
- One set of offsets: positions are byte offsets into the caller's UTF-8 (`Bytes`, an aegis domain) and ranges are
  `Span`s, so clusters, line breaks, bidi levels and words index the same text the same way.
- One table format. `tools/generate.zig`, with a file beside it for each part that has tables of its own (`bidi.zig`,
  `collation.zig`, `encoding.zig`, `idna.zig`, `mappings.zig`, `security.zig`), writes every table in `src/data/` from
  the files in `ucd/` as tries or sorted lists, and `bay test` fails unless regenerating reproduces them byte for byte.
- Each algorithm runs its standard's own conformance files in full, and where a reference implementation exists
  (ICU4C, encoding_rs) its outputs are checked in as digests the suite rebuilds and compares, never as vendored
  results. A difference that is the reference's own choice is written down beside the harness, not copied.

## Segmentation and width

Each segmentation reads forward and backward from one set of rules, and a boundary found backward is the one found from
the start of the text.

- Clusters decide each position from the text before it (the README says how).
- Words do too: the rules after WB4 read the last two classes it kept, the parity of a run of regional indicators and
  one class ahead, all found by reading back over what WB4 ignores. `joins` and its table of pairs answer both ways.
- A sentence can only end after a paragraph separator, or at the end of what follows a terminator (SB8 to SB11). So
  going back looks for one of the two, and from a terminator runs the forward rules (`Behind`) to the end of its run. No
  position is asked the whole rule set, and the cost is one reading of the sentence.
- `spanAt(text, offset)` is the segment that holds a byte, which is what a double click asks; it is the boundary before
  and the boundary after, and nothing of its own.

Cutting to a width (`width.prefix`, `width.suffix`) keeps whole clusters and stops at the first that does not fit, so a
long text costs what is kept. `width.fit` writes a text in a field: cut at either end, a mark where it was cut, spaces
where it is short. A wide cluster at the edge leaves a column, which the spaces fill, so a padded field is always as
wide as asked. By either measuring method a cut falls between clusters: a terminal that counts code points still shows
half a cluster as something else.

## Line breaking (UAX #14)

`line.Iterator(options)` takes CSS Text 3's two choices: `strictness` (`line-break`, §5.2) and `words` (`word-break`,
§5.1). They change what class the rules read of a code point and two of the rules, never the rules' order, so there is
one set of rules. The defaults are UAX #14 as it stands, which is CSS's `strict`. They are given at compile time, as
`grapheme.Iterator`'s are, since a value at run time would link the tables of every choice; code that names the type of
the default one writes `line.Iterator(.{})`, and code that calls `iterate` names nothing.

- The generated record holds the class LB1 resolves, where a conditional Japanese starter is a nonstarter. An option
  that needs the class before that reads the Line_Break property, and only for a nonstarter; one that needs the width
  reads East_Asian_Width. Neither table is linked by a program that keeps the defaults.
- `.break_all` reads letters and digits as ideographs, and then asks the cluster rules too, since a syllable or a
  conjunct is letters and must hold.
- Small kana may begin a line under `.loose` alone, which is CSS Text 3 since its draft of August 2026. UAX #14 (class
  CJ) and ICU still give them to `normal`.
- Where `.loose` reads a character as an ideograph, the rules are asked again with the character as it is, and either
  break counts: a looser line keeps the breaks of the default one.
- CSS's `anywhere` is a break between any two clusters: `graphemes` is that already.

## Bidirectional text (UAX #9)

Shaped for a layout engine: `bidi.Paragraph.resolve(text, start, options, buffers)` resolves one paragraph through
its separator (P1) and the caller loops; `levels` holds one level per byte (every byte of a code point the same), so
any offset the other parts give indexes it; `paragraph.line(span, runs)` applies L1 to the line the engine chose and
L2 into visual runs, and `Line.visual()` gives code points in visual order. `mirror` and `pairedBracket` are lookups;
L3 is not applied (optional, and the shaper orders marks).

- The rules run over units: a run of code points of one class is one unit, its first byte holding the class; ES,
  CS, B, S, paired brackets, isolate controls and X9's removed controls stand alone. Each unit links to the next
  through its slot (initiators to their PDIs, openers to their closers), so isolating run sequences are followed
  without searching. An all-left-to-right paragraph skips the rules: a first pass over the classes finds it, and
  writes no slot.
- Fixed stacks: 125 levels for X1–X8, 63 brackets for BD16.
- One engine for text and for a list of classes (`resolveClasses`), so BidiTest.txt and BidiCharacterTest.txt
  both run in full.
- L1 finds separators by their bytes and reads back over the whitespace before them, so a line is not decoded.

## Encodings (WHATWG Encoding Standard, and CP437)

`Decoder.init(encoding, options)` and `Encoder.init(encoding, options)` stream: `decode(writer, input, last)` and
`encode(writer, input, last)` keep the standard's state between pieces. BOM handling is an option (`.sniff`,
`.utf_8`, `.none`: the standard's "decode", "UTF-8 decode", "decode without BOM"). Errors: decoding `.replacement` or
`.fatal` (`Decoder.consumed` says how far it read); encoding `.html` or `.fatal` (`Encoder.unmappable`). `labels()`
lists the standard's labels, so a consumer keeps no second table.

- A decoder puts bytes back through the standard's "prepend" (a stack of 8), so the code follows the standard's
  steps. Without pending state it reads each whole sequence at once and falls back to the steps only at an error, a
  split sequence or an escape; ASCII runs go sixteen bytes at a time. Well-formed UTF-8, ASCII included, is checked
  and handed to the writer a whole run at a time.
- Tables: decode arrays by pointer; encode tries from code point to pointer (one jis0208 trie serves EUC-JP,
  ISO-2022-JP and Shift_JIS); Big5 decodes from u16 and a plane-2 bit. The encoding is a run-time value, so a program
  that decodes links every encoding's decoding tables, and one that encodes every encoding's encoding tables.
- CP437 (zip names) has no label in the standard: `.cp437` by value, all 256 bytes both ways.
- UTF-8 decoding is `utf8.decode` (maximal subparts) everywhere.

`guess.encoding(bytes, options)` is a part of its own above the decoders, so that decoding does not link it. It answers
with what the guess rests on (`Basis`), in the order of how much each proves: a byte order mark, the zero bytes of
UTF-16, ISO-2022-JP's escapes, nothing but ASCII, well-formed UTF-8, and last how well the bytes read.

- For the last, each candidate must decode the bytes without an error, and is then rated by what it makes of them. A
  double-byte encoding is rated by the rows its standard keeps for common characters (kana, hangul, the first level of
  Han), a single-byte one by whether the letters stand together: one script in a word, no capital after a small letter,
  no symbol against them. These are facts of the standards and of the character properties; there are no letter
  frequencies, which would be a table by language.
- So encodings that differ only in which accented letters they hold are not told apart: windows-1252 stands for the
  Latin ones except where windows-1250 or ISO-8859-2 reads letters that it reads as symbols. The README lists the
  candidates.

## Collation (UTS #10, CLDR root)

`compare(a, b, options)` re-reads the texts once per level and stops at the first level that decides, with no
buffers; `sortKey(writer, text, options)` writes bytes that compare as the strings do. Options: strength, alternate
(non-ignorable or shifted), case level and case first, numeric.

- Data: CLDR's allkeys_CLDR.txt and DUCET's implicit weights, one 32-bit element inline per code point where it has
  one, or a run in a shared array (expansions, contraction starters); implicit weights as UTS #10 computes them, so
  Han sorts by the implicit order CLDR's tests use (ICU's radical-stroke order is its own choice).
- Equal bytes are equal at every level, and texts that begin alike are read from the last ASCII letter of what they
  share that begins no contraction (`opens` says why nothing reaches across it). Sort keys, always written whole, are
  what the suite checks this against.
- Input is always taken through NFD (`normalize.Iterator(.nfd)`): one path. An FCD shortcut is a speed question.
- Discontiguous contractions look through 32 non-starters, normalization's run buffer.
- Numeric: a number carries the primary just below the digit zero's, its digit count, then digit pairs, so numbers
  sort after everything below the digits and before what only carries a digit's primary, as ICU orders them. A count
  past 16 bits takes six elements, so a number has no longest length.
- `backwards` weighs accents from the end of the text (French Canadian). `compare` counts the weights and then reads the
  longer text's from where the other's begin; a sort key writes them by halves, so its cost is the text's length times
  the logarithm of it and it holds nothing. Texts that begin alike are then read whole, since what they share no
  longer weighs the same at the same place.

### Tailorings

A language's order is the root's with changes, and CLDR publishes the changes as rules (UTS #35 part 5: `&N<ñ<<<Ñ`).
`tailoring.parse(rules, imports, buffers)` reads that text into the caller's buffers, and `Options.tailoring` takes the result.
Rules and not weights are what is handed in: they name characters, so data written for one version of the root table
holds for the next. The languages' rules themselves are data, and are not here.

- Every weight is 32 bits, the root table's in the high half. A tailored character has the weight of the root
  character it follows and, in the low half, its place after it, which is free in the root. So a tailoring moves no
  root weight, and what it leaves alone sorts as before. A sort key made without a tailoring has the high halves; with
  one it has both of a primary weight, since the root's reach the greatest of 16 bits, and at the other levels a place
  only where there is one, behind a mark above every root weight: seven bytes for most letters, where the root's key has
  five.
- While rules are read a low half names a node of a list, so that a later rule can put a character between two others;
  the places are counted when all are read.
- Rules are read twice: once for the sequences, which are then sorted, and once for the weights. A reset must find what
  every rule before it placed, and rules come from outside, so sorting at each reset would let a text of many resets
  take the square of its length.
- Text is always in NFD, so `ä` in a rule is a contraction of two code points, found as any other: contiguous, then
  across marks that do not block. There is no closure under canonical equivalence to make.
- `[reorder]` moves a script's block of primary weights, or that of spaces, punctuation, symbols, currency signs or
  digits. The blocks are found from the root table and the Script property when a rule asks; there is no table of them.
  A number's elements stand one weight below the digits, so digits that move leave that one free before them.
- `\uhhhh` is read as CLDR's text has it: the character, which still needs its quotation marks if it is syntax.
- The settings a rule text gives (`[caseFirst upper]`, `[backwards 2]`) are options, which `Tailoring.options` hands
  back.
- A prefix (`か|ー`, Japanese) is a sequence of the prefix and what follows, weighing the prefix's elements and then its
  own: what UTS #35 says it stands for. They are joined when all rules are read, since a later one may place the prefix.
  `<<<<` is a place at the quaternary level, in 16 bits an element had free; without such a rule that level is there
  only under `.shifted`, as before.
- The root has nothing that weighs only at the tertiary level, so what rules put there has the one tertiary weight above
  the root's (UTS #10, WF2). An accent before the root's first has a letter's own weight with a place in the upper half
  of 16 bits, above those of the accents rules put after a letter.
- `[import]` takes texts from a list the caller gives, with the names the rules write: which files there are and how a
  language falls back is the caller's to know. Texts import one another eight deep, so one that imports itself ends.
- Refused by name rather than read as something else: reset positions no language's rules have, and `[maxVariable]`.
- `[suppressContractions]` is a short list of ranges the root's contractions are asked against, and takes back none of the
  rules' own: every language that has it says it first. The root's "l·" goes by its dot, which is how CLDR has it.

### Finding, and taking accents off

Finding without case and accents and sorting share one mechanism: texts that `compare` calls equal at a strength are
what a search at that strength finds. `collation.find` therefore compares collation elements, through the same weighing,
and takes the same options, so `ß` is found by `ss` and a language's own letters stay letters. Text and needle are
weighed a grapheme cluster at a time: a match begins and ends on a cluster, and a contraction across clusters (Thai's
vowels before their consonant, `ch`) does not hide its parts from a search for one of them, as CLDR's search orders
also arrange.

Taking accents off (`normalize.stripAccents`) gives text back, which weights cannot. It is NFC with some marks left out
of the decomposition, so it runs through the canonical ordering and composition, and links no collation table. An accent
is a mark of the three Combining Diacritical Marks blocks, which are no one script's, that Unicode places by where it
stands on its letter (combining classes 200 and up). Class alone would take Arabic's hamza and Syriac's vowels, which
are spelling, and an overlay makes another symbol (`≠`): these stay.

## Security (UTS #39)

`skeleton(writer, text, options, buffers)` with a `Direction` (`.ltr`, the standard's skeleton; `.rtl`;
`.first_strong`; `.logical`, the internal skeleton), `confusable(a, b, ...)` → single, mixed or whole-script,
`resolvedScripts`, `restrictionLevel`, `identifierStatus`/`identifierType`, and `check(text, allowed)` → `Failures`
by name. One call of `check` runs every check, each in a pass of its own, and the caller reads the ones it wants,
rather than choosing checks by flags.

- The skeleton is four iterator steps (display order, decompose and order, drop default ignorables and map, order
  again), allocating nothing; display order uses `bidi` only where it can differ from logical order.
- The second ordering of a run past the 32-code-point buffer asks the first for one combining class at a time, and the
  first is given only the marks whose prototypes hold that class (or a starter, which ends the run). Ordering the
  whole run again for each class would cost the square of the classes.
- A profile is tested per NFC segment with canonical equivalence (the segment's code points or its NFD's), which
  matches ICU where a whole-string NFC-or-NFD test refused mixed cases.
- Not built: the whole-script confusable test of one string, CLDR exemplar characters, UAX #31 identifier syntax.

## Normalization and case

NFC, NFD, NFKC, NFKD, NFKC_Casefold and NFKC_Simple_Casefold go through one iterator path. NFKC_SCF shares
NFKC_Casefold's mapping pool with an index of its own. It is not closed under NFD, so its mapping is applied to the
text's code points as they are and composed after, and its quick check answers `maybe` where a mapping can write the
code point (U+0345).

Casing by language is in code, as SpecialCasing.txt's few conditions are. Dutch (`ij` capitalized as one letter) and
Armenian (`և` as `ԵՎ`) are not in that file; they are CLDR's, two mappings that a table would not make shorter.

## Names

A name is its words: every distinct word once, sorted by length so that a word's number says where its text is, and a
name as its words' numbers, 206 of them in one byte and the rest in two. Sixteen names share an offset. That is a
third of the text and needs no decompressor: joining the words is all there is to do.

- What the standard's rules name (Hangul syllables, NR1; numbered ideographs, NR2) is made by the rules, not stored.
- `find` hashes the name as LM2 folds it, so exact and loose searches share one table of buckets, and reads the names of
  one bucket. `src/naming.zig` holds the folding and the hash, and the generator reads the same file; it fails if two code
  points' names or aliases fold to one.
- Corrected names are aliases. `of` gives the name the standard fixed, `BRAKCET` included.
- Numeric values are a whole number or a fraction, not a float: a third is a third, and 10^16 is exact.
- Age's ranges are what each version added. `\p{Age=3.2}` in a regular expression is all that was there by then, which the
  caller unites by `Age.isIn`; ranges of every version in full would be most of the code space thirty times.

## Scope

The README's Scope lists what xenoglyph leaves out: the languages' own data (collation rules among it), dictionary
segmentation, shaping and rendering (widths are a monospace terminal's cells), identifier syntax, and the deprecated or
optional parts of the standards.
