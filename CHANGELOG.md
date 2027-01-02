# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project
adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.8.2] - 2027-01-02

### Added

- `cldr_version`: the release of CLDR whose root collation `collation` sorts by.

### Changed

- Developed on preflight 0.31.0.

## [0.8.1] - 2026-12-31

### Added

- Character names both ways: `names.of(cp, buffer)` gives a code point's name, `names.find(name, match)` the code point
  of a name or an alias, exactly or loosely (UAX #44's LM2), and `names.aliases(cp)` its other names with what each is
  for (`names.Kind`).
- `numericType(cp)` and `numericValue(cp)`: Numeric_Type, and Numeric_Value as a `NumericValue`, a whole number or a
  fraction.
- `block(cp)`, with `properties.blockRange(b)` and `properties.blockNamed(name, match)`.
- `age(cp)`: the version that first assigned a code point, with `Age.isIn`, `Age.version`, `properties.ageRanges(a)` and
  `properties.ageNamed(name, match)`.
- `verticalOrientation(cp)`: Vertical_Orientation (UAX #50).

### Changed

- Developed on preflight 0.28.0.

## [0.8.0] - 2026-12-29

### Breaking

- `case.Language` has two members more, `case.Language.dutch` and `case.Language.armenian`, for a `switch` over it.
  `case.Iterator.dutch_j` is new private state.
- `line.Iterator` takes its options at compile time: `line.Iterator(.{})` for `line.Iterator`, the type `line.iterate`,
  also `lines`, returns. Private state is new: `line.Behind.ends_line`, `line.Behind.in_word` and
  `line.Iterator.clusters`.
- `collation.Element` holds each weight in 32 bits, the root table's in the high half: `collation.Element.secondary` and
  `collation.Element.tertiary` are `u32`, and `collation.Element.case` is new, with a default. Private state of
  `collation.Elements` is new: `collation.Elements.tailoring`. `compare` and `sortKey` are called as before, and a sort
  key without a tailoring has the same bytes.

### Added

- `case.Language.dutch`, which titlecases an initial `ij` as one letter (`IJsland`), and `case.Language.armenian`, which
  uppercases `և` to `ԵՎ`, as CLDR and ICU have them.
- `guess.encoding(bytes, options)` guesses the encoding of bytes that nothing names it for, with what the guess rests on
  (`guess.Basis`: a byte order mark, UTF-16's zero bytes, ISO-2022-JP's escapes, ASCII, valid UTF-8, or how the bytes
  read in each of `Options.candidates`) and how well they read.
- `normalize.stripAccents(w, text)` writes a text without its accents, in NFC, and `normalize.Unaccented` gives its code
  points. Letters of their own (ø, ß), overlays and the marks of a script's own spelling stay.
- `line.Options`, for `line.Iterator`: CSS's `line-break` as `strictness` (`.strict`, `.normal`, `.loose`, with
  `chinese_or_japanese`) and its `word-break` as `words` (`.normal`, `.break_all`, `.keep_all`). The defaults are UAX
  #14's rules, as before.
- Sorting in a language's order: `tailoring.parse(rules, imports, buffers, failed)` reads rules in CLDR's syntax (UTS
  #35, part 5) into a `collation.Tailoring`, `tailoring.Room(n)` is the memory for one, `Options.tailoring` takes it, and
  `Tailoring.options` gives it with the settings the rules ask for. The languages' rules are not in the package.
- Finding without case or accents: `collation.find(text, needle, options)` gives the first part of a text that is equal to
  another at `Options.strength`, as a span of whole grapheme clusters, and `collation.matches` each in turn.
- `collation.Options.backwards`: accents weigh from the end of the text, as in Canadian French.
- `collation.Elements.init` and `next`, `collation.rootElement`: the collation elements of a text, and a code point's in
  the root table.
- `width.prefix(text, room, options)` and `width.suffix(text, room, options)`: the longest start or end of a text that
  fits a number of columns, in whole grapheme clusters, as a `width.Part` (its span and its columns).
- `width.fit(w, text, columns, how, options)`: a text written in a field, cut at either end with a mark where it was
  cut, or filled with spaces after it, before it or around it (`width.Fit`).
- Words and sentences backward and from any offset: `word.boundaryBefore(text, offset)` and
  `sentence.boundaryBefore(text, offset)`, `word.spanAt(text, offset)` and `sentence.spanAt(text, offset)` for the
  segment that holds a byte, and `initAt`, `prev` and `prevSpan` on `word.Iterator` and `sentence.Iterator`.

### Changed

- Requires Zig 0.17.1 (`minimum_zig_version`).
- Pins aegis 0.7.0.

## [0.7.0] - 2026-12-25

### Breaking

- The writer comes first in the twelve functions that write, before a comptime argument too, as in
  `std.Io.Writer.print`. Return types and error sets are the same. Write:
  - `normalize.write(w, form, text)` for `normalize.write(form, text, w)`;
  - `case.write(w, mapping, text, options)` for `case.write(mapping, text, w, options)`;
  - `idna.toAscii(w, name, options)` for `idna.toAscii(name, w, options)`;
  - `idna.toUnicode(w, name, options)` for `idna.toUnicode(name, w, options)`;
  - `encoding.decode(w, encoding, bytes, options)` for `encoding.decode(encoding, bytes, w, options)`;
  - `encoding.encode(w, encoding, text, options)` for `encoding.encode(encoding, text, w, options)`;
  - `encoding.Decoder.decode(w, input, last)` for `encoding.Decoder.decode(input, last, w)`;
  - `encoding.Encoder.encode(w, input, last)` for `encoding.Encoder.encode(input, last, w)`;
  - `utf8.encode(w, iterator)` for `utf8.encode(iterator, w)`;
  - `punycode.encode(w, code_points)` for `punycode.encode(code_points, w)`, also as `idna.punycode.encode`;
  - `security.skeleton(w, text, options, buffers)` for `security.skeleton(text, w, options, buffers)`;
  - `collation.sortKey(w, text, options)` for `collation.sortKey(text, w, options)`.
- Internal state has other types, and none is for a caller: `security.Skeleton.steps`, `collation.Elements.number_counted`,
  which is gone, and `security.Mapped`, a step inside a skeleton: its fields `security.Mapped.inner`,
  `security.Mapped.before`, `security.Mapped.read`, `security.Mapped.prototype` and `security.Mapped.index`, what
  `security.Mapped.next`, `security.Mapped.seek` and `security.Mapped.position` work on, and the
  `security.Mapped.Position` it goes back to (`security.Mapped.Position.state`, `security.Mapped.Position.read`,
  `security.Mapped.Position.index` and `security.Mapped.Position.eql`).

### Fixed

- `encoding.decode`, `encoding.encode`, `Decoder.decode` and `Encoder.encode` write to a writer with a buffer of any
  size. A run of UTF-8 longer than the buffer of a writer that drains (a file's, a socket's) is written whole, and a
  fixed writer takes any output that fits the room left in it.
- `idna.Options.ignore_invalid_punycode` keeps an ASCII label after `xn--` that does not decode as it is, with no
  failure, whatever `check_hyphens` is. Of the checks only `std3_rules` and `verify_dns_length` hold for it.
- `encoding.Encoder.consumed` at an unmappable code point in `.fatal` mode is the bytes before it, also where the code
  point was split between pieces.
- `encoding.Decoder.consumed` at a malformed sequence in `.fatal` mode is the bytes up to the one the error was found
  at, with `.bom = .sniff` and `.utf_8` too: what sniffing for a BOM looked at past it is not counted, and not held.
- `word.boundaryAfter` and `sentence.boundaryAfter` at the end of the text, of an empty one too, give that end.
- `security.skeleton` and `security.confusable` read a run of more than 32 marks a few times for each combining class
  in it: a cost proportional to the run and its classes, as normalizing's is.
- `security.check` finds no hidden overlay in `İ` (U+0130), nor in `I` with U+0307, the same text: any name holding the
  Turkish letter failed.
- `case.write(.title)` and `case.Iterator(.title)` with `.language = .turkic` keep the dot of a word's first letter
  written `I` and U+0307, as they do that of `İ`: the word began with a dotless `I`.
- `collation.compare` and `collation.sortKey` under `.numeric` order numbers of any length: past 65,534 digits a longer
  number could sort before a shorter one or equal it. Sort keys of shorter numbers are the same.
- `security.skeleton`, `security.confusable` and `security.Skeleton` take text of any length in display order: a
  paragraph longer than `bidi.max_paragraph` bytes stopped the program, and is now shown as several.

### Changed

- Pins aegis 0.6.0.
- `collation.compare` answers for equal texts from their bytes, and reads two texts that begin alike from the last ASCII letter they share that begins no contraction, at every level. The order is the same.
- `encoding.decode` and `encoding.Decoder` hand ASCII in UTF-8 input to the writer in whole runs, as they do the rest of well-formed UTF-8: 64 KiB into a writer with no buffer is one write.
- `normalize.equal`, `case.equal` and `security.confusable` answer for two texts of the same bytes without transforming them.
- `security.check` tests the text against the identifier profile once, where its restriction level tested it again.
- Normalizing, collating, caseless matching and skeletons read each starter's combining class once, not twice.
- Composing (`.nfc`, `.nfkc`, `.nfkc_casefold`, `security.check`) searches the pairs only for a code point that composes with something before it.
- `case.write`, `case.Iterator` and `case.equal(.default)` read no combining class without a language; `case.Iterator`'s `behind` then keeps `cased` alone, and nothing when folding.
- `bidi.Paragraph.resolve` and `bidi.resolveClasses` leave the scratch slots of a paragraph with nothing right-to-left in it unwritten.
- `case.equal(.canonical)`, `case.equal(.identifier)`, `security.skeleton` and `security.confusable` copy their state to go back to only for a run that has combining marks, where they copied it for every letter; `security.Skeleton` is smaller, holding its first step once.

## [0.6.3] - 2026-12-20

### Changed

- Development on preflight 0.23.1, the workflow generated for it; `site` in ci/preflight.json says what the package
  is in a release's `site.json`.
- The development build pins shakedown 0.8.0, its release, where it pinned commit b99b768.
- Development on preflight 0.21.1, the workflow generated for it. The consumer check no longer lists its packages by hand (`.packages`, gone in preflight 0.21): its build reads what a fetch of the package brings from its manifest.
- Development: a test names `std.lang.Endian` and the encoding tables' generator `std.bit_set.Dynamic`, where they named Zig 0.17's deprecated aliases `std.builtin.Endian` and `std.DynamicBitSetUnmanaged`.
- Word breaking's table of class pairs is written out, where it was built at compile time by asking the rules every context: about 2.4 s of analysis in every compile that breaks words (a Debug test compile 4 to 5 s, now 1 s). A test asks the rules again and names any entry that differs.
- The nightly tier runs the riscv64 suite in four shards (`"shards": {"riscv64": 4}` in ci/workflow.json), where one job under QEMU ran it whole.
- Pins aegis 0.5.1.

## [0.6.2] - 2026-11-25

### Changed

- Pins aegis 0.5.0.

## [0.6.1] - 2026-11-21

### Changed

- Pins aegis 0.4.0.

## [0.6.0] - 2026-11-21

### Breaking

- `encoding.Encoder.held` holds the encoder's pending bytes as an `encoding.Encoder.Held` (a bounded array), where it was a `[4]u8` beside `encoding.Encoder.held_len`, which is gone.
- Fields whose types became public (Changed, below) now name those types: `bidi.Scratch.kind`, `case.Iterator().behind`, `line.Iterator.behind`, `encoding.Decoder.iso_output_state`, `encoding.Encoder.iso` and `security.Skeleton.steps`. Their values are what they were; a caller that spelled the old type out (by `@TypeOf`) sees the new name.

### Added

- `encoding.labels()`: every label of the WHATWG Encoding Standard with the encoding it names (`encoding.Label`), in the table's sorted order, the table itself with nothing allocated. A caller can list what `forLabel` takes, as relic's encoding generator does to try each label against an iconv; `forLabel` reads each entry back as its encoding.
- `idna.check2008(name)`: IDNA2008's validity of a name as written (RFC 5891 §5.3 to 5.5, RFC 5892, RFC 5893), with no UTS #46 mapping: each label against RFC 5892's derived property values with the ContextJ and ContextO rules of its Appendix A (A.3 to A.9 new), NFC, hyphens, a leading combining mark, the Bidi rule, and lengths in A-label form; an `xn--` label (in any case) must decode to a valid U-label that encodes back to it. `idna.Failures2008` says what failed. JSON Schema's `idn-hostname`.
- `idna.status2008(cp)` and `classes.Idna2008`: a code point's derived property (PVALID, CONTEXTJ, CONTEXTO, DISALLOWED, UNASSIGNED), derived by RFC 5892's algorithm from the UCD 18.0.0 into the IDNA table (its three spare bits; the table is no larger). The generator reads two more UCD files, Blocks.txt and HangulSyllableType.txt. It equals IANA's table for Unicode 12.0.0 at every code point that table assigns.
- Grapheme_Cluster_Break, Word_Break and Sentence_Break as a regular expression's class reads them: `properties.graphemeBreakRanges`, `wordBreakRanges` and `sentenceBreakRanges`, each value's code points as sorted ranges, and `graphemeBreakNamed`, `wordBreakNamed` and `sentenceBreakNamed`, each value by every name PropertyValueAliases.txt gives it, exactly or loosely. A value it keeps that no code point has any more (`E_Base`, `E_Modifier`, `Glue_After_Zwj`, `E_Base_GAZ`) names nothing. Generated with the other ranges.
- Each property value's code points as sorted ranges, for a caller that needs the whole set (a regular expression's class): `properties.generalCategoryRanges`, `scriptRanges`, `scriptExtensionRanges`, `coreRanges` (DerivedCoreProperties' binary properties) and `whiteSpaceRanges`; and `case.simpleFoldOrbit`, every code point that simple case folding takes to the same one. Generated with the other tables (`src/data/ranges.zig`).
- Every binary property of PropList.txt, DerivedCoreProperties.txt, emoji-data.txt and DerivedNormalizationProps.txt, and Bidi_Mirrored, as `properties.Binary` with `binaryRanges`; General_Category's groups (L, LC, M, N, P, S, Z, C) as `GeneralCategory.Group`, with `within` and `generalCategoryGroupRanges`.
- Properties and values found by name, by every name and alias PropertyAliases.txt and PropertyValueAliases.txt give them, exactly (as ECMA-262 compares them) or by UAX #44's LM3 (as UTS #18 does): `propertyNamed`, `binaryNamed`, `scriptNamed`, `generalCategoryNamed`. ucd/ carries PropertyAliases.txt 18.0.0.
- `case.nextFolding`: the next code point with a simple folding orbit, so a class closes under folding orbit by orbit, not code point by code point.

### Changed

- xenoglyph's own development holds it to the family's policy: `"policy": "family"` in ci/preflight.json, beside the hardened profile ci/workflow.json already declares; the hardened and hardened-tsan legs pass.
- The development build pins preflight ci-standard 9c18016 and shakedown b99b768, the family's target, where it pinned preflight f991816 and shakedown 327bc61; ci.yml regenerated (`bay dev generate`).
- The test durations the release tier recorded (`ci/durations.json`, `ci/costs.json`, from run 43747464408's record) size the riscv64 suite under QEMU into two jobs, by preflight's plan: as one job, the suite (997 s of the tests that ran, the exhaustive encoding test 576 s of it) ran out of its 20 minutes with the conformance tests unstarted.
- Pins aegis f52eabe (the aegis line, with `Id.raws`), the one aegis the family moves to together; the development build pins preflight ci-standard f991816 and shakedown 327bc61, whose fuzz runner takes the options preflight passes it; ci.yml regenerated (`bay generate`).
- Pins aegis a0c467e, still 0.2.4: additive commits after 3c0b13e (the role declarations a linter reads, `lint_rules`; `Secret.make`), the aegis the development build's preflight selects. Nothing xenoglyph calls changed.
- aegis 0.3: its contracts are `assert.invariant`, the one always-on assertion, where `assert.pre` and `assert.post` were its other names.
- The types of public structs' fields are public themselves, so a caller can name what it holds: `bidi.Kind`, `canonical`'s `Long`, `collation.Elements`, `encoding.Iso2022Event`, `encoding.IsoEncode` and `Encoder.Held`, `grapheme.Class`, `line.Behind`, `case`'s `Behind` and `Queue`, `normalize.Expansion`, and `security.Ascii` and `security.Mapped`.
- Internally, offsets and widths are computed in their aegis units, buffers kept by hand are `aegis.bounded.Array`, and the bidi stack is a bounded array of its own; output is unchanged.
- `properties.Property`, what `propertyNamed` returns, grew three cases: `grapheme_cluster_break`, `word_break` and `sentence_break` (Added, below). A switch over it names them.
- Mixed operators are parenthesized where Zig master refuses them as ambiguous (`a >> b & c`, `a | b << c`, `a * b % c`, `a and b or c`): the parentheses say what Zig 0.17 already did, and nothing changes at runtime.
- Pins aegis 0.3.0.

## [0.5.1] - 2026-10-27

### Changed

- Pins aegis 0.2.1, the 0.2 line: `SecretBytes` holds no allocator.

## [0.5.0] - 2026-10-25

### Breaking

- `normalize.Form` has a sixth value, `.nfkc_simple_casefold`, so an exhaustive switch over it needs a case for it.
- `encoding.Decoder`'s ISO-2022-JP state is aegis's `state.Machine`, every transition the standard's decoder takes declared: the fields `iso_state` and `iso_output_state` (an `Iso2022`) are `iso` (the machine's runtime) and `iso_output_state` (the event back to the output state). They are the decoder's own state, which no caller sets.

### Added

- `security`: UTS #39, Unicode Security Mechanisms, for Unicode 18.0.0, as ICU's spoof checker. `security.skeleton(text, writer, options, buffers)` and the iterator `security.Skeleton`: a text's skeleton, as shown left to right (UTS #39's `skeleton`), right to left, by its first strong character, or in logical order (internalSkeleton), with `security.Direction`, `security.Options` and `security.Buffers`; nothing allocated. `security.confusable(a, b, options, buffers)` and `security.Confusability`: single-, mixed- or whole-script confusables. `security.resolvedScripts(text)`, `security.ScriptSet` and `security.WritingSystem`: augmented and resolved script sets with Hanb, Hntl, Jpan and Kore. `security.restrictionLevel(text)` and `security.RestrictionLevel` with the General Security Profile. `security.check(text, allowed)` and `security.Failures`: characters outside the profile, restriction level, mixed numbers, repeated nonspacing marks, runs of more than four, hidden overlays. `security.identifierStatus(cp)`, `security.identifierType(cp)`, `security.IdentifierStatus`, `security.IdentifierType`. Tables generated from confusables.txt, IdentifierType.txt and IdentifierStatus.txt; UTS #39's examples pass, and skeletons, confusables, restriction levels and checks match ICU4C 78's spoof checker.
- `case.softDotted(cp)`: Soft_Dotted.
- `normalize.Form.nfkc_simple_casefold`: toNFKC_Simple_Casefold (NFKC_Simple_Casefold of DerivedNormalizationProps.txt, then NFC), through `write`, `Iterator`, `isNormalized`, `quickCheck`, `equal` and `decompose`. Every code point is the file's; it matches ICU4C 78's nfkc_scf normalizer, but where ICU's output is not in NFC.
- `collation`: the Unicode Collation Algorithm (UTS #10) with CLDR's root collation (CLDR 49, UCA 18.0.0). `collation.compare` orders two texts and `collation.sortKey` writes bytes that order as their texts do; neither allocates. `collation.Options`: `strength` (primary to identical), `alternate` (non-ignorable or shifted, CLDR's variable top), `case_first`, `case_level`, `numeric`; `collation.Strength`. Input in any normalization form; contractions contiguous and discontiguous; implicit weights for Han, Tangut, Nushu, Khitan, Jurchen, Seal and unassigned code points. CLDR's CollationTest_CLDR_NON_IGNORABLE.txt and _SHIFTED.txt pass in full, and every combination of the options orders generated text as ICU4C 78's root collator does.

### Changed

- Development: preflight 0.18.1, with the aegis pack's rules A001-A021 at gate. The generator reads files with aegis's `own.readFile`, and `bidi`'s bracket stack is aegis's `bounded.Array`.
- Pins aegis 0.1.18.
- Development: `bench/security.zig`, UTS #39's rows: skeletons left to right and right to left, confusables (with the next identifier, and with itself), restriction levels and checks, in four scripts.
- Development: `bench/collation.zig`, collation's rows: names sorted and given sort keys in six languages, under shifted and numeric, and a comparison that reads every level to its end.
- Development: the rivals' harnesses (SheenBidi and ICU for bidi, encoding_rs for the encodings) are out of the repository; `bench/` holds xenoglyph's own rows only.

## [0.4.3] - 2026-10-25

### Added

- `bidi`: the Unicode Bidirectional Algorithm (UAX #9) for a layout engine. `bidi.Paragraph.resolve` resolves a paragraph's embedding levels, given or auto-detected direction, into a level for every byte of the caller's UTF-8 text; `Paragraph.runs` gives its level runs, and `Paragraph.line` reorders a line the engine has broken (L1 per line, then L2) into runs in visual order, whose `visual()` gives each code point's offset in display order. Every offset is a byte offset into the text, as `lines` and `graphemes` give them; nothing is allocated: the caller gives a level and a 4-byte slot a byte. `bidi.mirror` (Bidi_Mirroring_Glyph) and `bidi.pairedBracket` (Bidi_Paired_Bracket and its type), from BidiMirroring.txt and BidiBrackets.txt. `bidi.resolveClasses` and `bidi.reorderClasses` run the same algorithm on classes alone. BidiTest.txt and BidiCharacterTest.txt pass in full.
- `encoding`: character encodings both ways, streaming, as the WHATWG Encoding Standard states them: UTF-8, its 28 single-byte encodings, GBK, gb18030, Big5, EUC-JP, ISO-2022-JP, Shift_JIS, EUC-KR, replacement, UTF-16BE/LE and x-user-defined, and IBM code page 437 for zip names. `encoding.Decoder` writes UTF-8 and `encoding.Encoder` reads it, each taking input in pieces and holding the standard's state between them; the standard's BOM sniffing ("decode", "UTF-8 decode", "decode without BOM") and error modes (replacement or fatal decoding, html or fatal encoding); `encoding.forLabel` (the standard's labels), `name`, `outputEncoding`. Tables generated from the standard's index files and CP437.TXT; encoding_rs's vectors pass byte for byte both ways, and every encoding matches encoding_rs 0.8.42 over every input of one and two bytes and every scalar value.
- `utf8.wellFormed`: how many bytes a string starts with that are well-formed UTF-8, sixteen bytes at a time.

## [0.4.2] - 2026-10-24

### Changed

- Development: the lint gates glint's A005 as well (the aegis pack's five rules at gate).
- Development: `bay ucd` writes the tables from `ucd/`, where `bay generate` did: `generate` is preflight's step, which makes the CI caller for the package's pins, and a package step of that name ran in its place.
- Pins aegis 0.1.17.

## [0.4.1] - 2026-10-14

### Changed

- Pins aegis 0.1.8.

## [0.4.0] - 2026-10-14

### Added

- `idna`: internationalized domain names as UTS #46 processes them, with Nontransitional Processing. `toAscii` gives the name DNS looks up and `toUnicode` the name to show; each maps through the IDNA Mapping Table, normalizes to NFC, decodes `xn--` labels and checks every label (STD3 rules, hyphens, a leading combining mark, the Bidi rule of RFC 5893, the ContextJ rules of RFC 5892, DNS lengths), and returns `Failures` by name. `Options` defaults to UTS #46's strict settings; `Options.url` is the URL Standard's. All 6,396 test lines of IdnaTestV2.txt pass.
- `punycode`: RFC 3492's `encode` and `decode`.
- `bidiClass` and `joiningType`: Bidi_Class, with the defaults DerivedBidiClass.txt gives unassigned code points, and Joining_Type.

## [0.3.1] - 2026-10-14

### Changed

- Pins aegis 0.1.6.

## [0.3.0] - 2026-10-13

### Breaking

- `case.equalFold(a, b, options)` is `case.equal(.default, a, b, options)`:
  `case.equal` takes a `case.Match`, one of the caseless matches of the Unicode
  Standard's chapter 3.13.
- `normalize.Form` has a fifth value, `.nfkc_casefold`, so an exhaustive switch
  over it needs a case for it.

### Added

- Grapheme clusters backward: `grapheme.Iterator.prev` and `prevSpan` step back a
  cluster from any boundary, `Iterator.initAt` starts at any boundary,
  `grapheme.boundaryBefore` gives the last boundary before any byte offset and
  `grapheme.boundaryAfter` the end of the cluster that starts at a boundary,
  under both tailorings and with no allocation. The text before is read only as
  far back as the rule that decides a position needs (GB9c, GB11, GB12 and GB13
  included), never from the start of the text.
- NFKC_Casefold: `normalize.Form.nfkc_casefold` is toNFKC_Casefold, through
  `write`, `Iterator`, `isNormalized`, `quickCheck`, `equal` and `decompose`,
  generated from DerivedNormalizationProps.txt.
- Caseless matching: `case.equal` with `.default` (D144), `.canonical` (D145,
  canonical caseless match) and `.identifier` (D147, identifier caseless match,
  through NFKC_Casefold).

## [0.2.0] - 2026-10-13

### Breaking

- Byte offsets and lengths, terminal columns and cluster counts are distinct aegis
  domains: `Span.start` and `Span.end` are `Bytes` (`aegis.units.Bytes(usize)`),
  `width.codepoint`, `width.cluster` and `width.string` return `Columns`, and
  `grapheme.count` returns `Clusters`; read a number with `.raw()`. `Span.len`
  returns `Bytes`. `word.boundaryAfter` and `sentence.boundaryAfter` take and
  return `Bytes`. The iterators' `index` fields are private; `offset()` returns
  where the next segment starts.

### Added

- `Span.of(text)`, the part of a text a span covers, and `Span.fromRaw`.

### Changed

- Depends on aegis 0.1.3, std only. A generated table entry is checked against
  its property's values in every build mode, as are the narrowings in case
  mapping and decomposition.
- The source checks gate glint's aegis rules A001 to A004.
- The release tier runs preflight's hardened profile: the suite with safety on,
  a bounded fuzz campaign over its properties, and ThreadSanitizer on Linux. `bay
  unit` runs the suite alone.

## [0.1.1] - 2026-10-13

### Added

- Line break opportunities (UAX #14) of Unicode 18.0.0: `lines`, `line.Iterator`,
  whose `nextBreak` says where a break is mandatory.
- Normalization (UAX #15): `normalize.write`, `normalize.Iterator`,
  `isNormalized`, `quickCheck`, `equal`, `combiningClass`, `decompose` and `compose`,
  for NFD, NFC, NFKD and NFKC, exact for any input with no allocation.
- Case mapping and folding: `case.write`, `case.Iterator` and `case.equalFold` for
  lowercase, uppercase, titlecase and full folding, with Final_Sigma and the
  Lithuanian and Turkic tailorings; `simpleLower`, `simpleUpper`, `simpleTitle`
  and `simpleFold`.

### Fixed

- The table generator builds for the host's baseline CPU, so CI, which runs a
  binary built on one runner on another, can run the table check on any runner.

## [0.1.0] - 2026-10-13

### Added

- Grapheme clusters (UAX #29) of Unicode 18.0.0, with GB9c's Indic conjuncts
  and GB11's emoji sequences: `graphemes`, `grapheme.Iterator`, `grapheme.count`,
  and `grapheme.Breaker` for code points that arrive one at a time. `Rules`
  tailors controls (`.as_other`) and emoji modifiers (`.after_base`, as UTS #51
  shows them); `Rules.terminal` sets both.
- Word and sentence boundaries (UAX #29): `words`, `word.isWordLike`, `sentences`.
- Terminal widths: `width.string`, `width.cluster` and `width.codepoint`, by
  cluster or by code point, with East_Asian_Width Ambiguous narrow or wide.
- Properties: `generalCategory`, `script`, `scriptExtensions`, `eastAsianWidth`,
  `graphemeBreak`, `indicConjunctBreak`, `wordBreak`, `sentenceBreak`, `lineBreak`,
  `emoji` and `core` (the binary properties of DerivedCoreProperties.txt).
- `utf8.decode` and `utf8.Iterator`, reading each maximal subpart of an
  ill-formed sequence as U+FFFD.
- The tables are generated from the Unicode Character Database 18.0.0 by
  `tools/generate.zig` and committed; `bay test` checks that regenerating
  reproduces them byte for byte.

[Unreleased]: https://github.com/pedronaugusto/xenoglyph/commits/main
