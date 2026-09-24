//! The corpus bytes are embedded once and read directly without startup allocation.

/// The generated, little-endian Cicero language model.
pub const bytes = @embedFile("model.bin");
