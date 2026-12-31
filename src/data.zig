//! The generated tables, one file each in data/; tools/generate.zig writes
//! them from the UCD files in ucd/.
pub const cluster = @import("data/cluster.zig");
pub const general_category = @import("data/general_category.zig");
pub const east_asian_width = @import("data/east_asian_width.zig");
pub const word_break = @import("data/word_break.zig");
pub const sentence_break = @import("data/sentence_break.zig");
pub const line_break = @import("data/line_break.zig");
pub const emoji = @import("data/emoji.zig");
pub const core = @import("data/core.zig");
pub const script = @import("data/script.zig");
pub const wrapping = @import("data/wrapping.zig");
pub const normalization = @import("data/normalization.zig");
pub const casing = @import("data/casing.zig");
pub const idna = @import("data/idna.zig");
pub const bidi = @import("data/bidi.zig");
pub const encoding = @import("data/encoding.zig");
pub const collation = @import("data/collation.zig");
pub const security = @import("data/security.zig");
pub const numeric = @import("data/numeric.zig");
pub const block = @import("data/block.zig");
pub const age = @import("data/age.zig");
pub const vertical_orientation = @import("data/vertical_orientation.zig");
pub const names = @import("data/names.zig");
pub const ranges = @import("data/ranges.zig");
