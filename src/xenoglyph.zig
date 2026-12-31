//! Unicode text handling, from the Unicode Character Database 18.0.0:
//! grapheme, word and sentence segmentation (UAX #29), line breaking (UAX
//! #14), normalization (UAX #15), case, bidirectional text (UAX #9), collation
//! in CLDR's root order or a language's (UTS #10), the security mechanisms of UTS #39,
//! terminal cell widths and character properties; internationalized domain
//! names (UTS #46, IDNA2008) and Punycode; and the WHATWG Encoding Standard's
//! encodings. Nothing allocates.
const std = @import("std");
const domains = @import("domains.zig");

pub const utf8 = @import("utf8.zig");
pub const grapheme = @import("grapheme.zig");
pub const word = @import("word.zig");
pub const sentence = @import("sentence.zig");
pub const width = @import("width.zig");
pub const line = @import("line.zig");
pub const normalize = @import("normalize.zig");
pub const case = @import("case.zig");
pub const properties = @import("properties.zig");
pub const idna = @import("idna.zig");
pub const punycode = @import("punycode.zig");
pub const bidi = @import("bidi.zig");
pub const encoding = @import("encoding.zig");
pub const guess = @import("guess.zig");
pub const collation = @import("collation.zig");
pub const tailoring = @import("tailoring.zig");
pub const security = @import("security.zig");
pub const names = @import("names.zig");

/// A number of bytes: a length, or an offset into a text.
pub const Bytes = domains.Bytes;
/// A byte range of a text.
pub const Span = domains.Span;
/// A number of terminal columns.
pub const Columns = domains.Columns;
/// A number of grapheme clusters.
pub const Clusters = domains.Clusters;

pub const unicode_version = properties.unicode_version;
pub const cldr_version = collation.cldr_version;

pub const GeneralCategory = properties.GeneralCategory;
pub const EastAsianWidth = properties.EastAsianWidth;
pub const GraphemeBreak = properties.GraphemeBreak;
pub const IndicConjunctBreak = properties.IndicConjunctBreak;
pub const WordBreak = properties.WordBreak;
pub const SentenceBreak = properties.SentenceBreak;
pub const LineBreak = properties.LineBreak;
pub const Emoji = properties.Emoji;
pub const Core = properties.Core;
pub const Script = properties.Script;
pub const BidiClass = properties.BidiClass;
pub const JoiningType = properties.JoiningType;
pub const NumericType = properties.NumericType;
pub const NumericValue = properties.NumericValue;
pub const Block = properties.Block;
pub const Age = properties.Age;
pub const VerticalOrientation = properties.VerticalOrientation;

pub const generalCategory = properties.generalCategory;
pub const eastAsianWidth = properties.eastAsianWidth;
pub const graphemeBreak = properties.graphemeBreak;
pub const indicConjunctBreak = properties.indicConjunctBreak;
pub const wordBreak = properties.wordBreak;
pub const sentenceBreak = properties.sentenceBreak;
pub const lineBreak = properties.lineBreak;
pub const emoji = properties.emoji;
pub const core = properties.core;
pub const script = properties.script;
pub const scriptExtensions = properties.scriptExtensions;
pub const bidiClass = properties.bidiClass;
pub const joiningType = properties.joiningType;
pub const numericType = properties.numericType;
pub const numericValue = properties.numericValue;
pub const block = properties.block;
pub const age = properties.age;
pub const verticalOrientation = properties.verticalOrientation;

/// The grapheme clusters of a string (UAX #29).
pub const graphemes = grapheme.iterate;
/// The words of a string and the runs between them (UAX #29).
pub const words = word.iterate;
/// The sentences of a string (UAX #29).
pub const sentences = sentence.iterate;
/// The line break opportunities of a string (UAX #14).
pub const lines = line.iterate;

test {
    std.testing.refAllDecls(@This());
}
