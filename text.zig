// Derived from EastAsianWidth-18.0.0.txt (2026-06-29).
// Source: https://www.unicode.org/Public/18.0.0/ucd/EastAsianWidth.txt
// Includes W and F properties; adjacent ranges are merged.
// East Asian Width alone does not determine full terminal cell width.
// Paste into text.zig alongside the Interval struct.
// SPDX-License-Identifier: Unicode-3.0
// https://www.unicode.org/license.txt
//
// UNICODE LICENSE V3
//
// COPYRIGHT AND PERMISSION NOTICE
//
// Copyright © 1991-2026 Unicode, Inc.
//
// NOTICE TO USER: Carefully read the following legal agreement. BY
// DOWNLOADING, INSTALLING, COPYING OR OTHERWISE USING DATA FILES, AND/OR
// SOFTWARE, YOU UNEQUIVOCALLY ACCEPT, AND AGREE TO BE BOUND BY, ALL OF THE
// TERMS AND CONDITIONS OF THIS AGREEMENT. IF YOU DO NOT AGREE, DO NOT
// DOWNLOAD, INSTALL, COPY, DISTRIBUTE OR USE THE DATA FILES OR SOFTWARE.
//
// Permission is hereby granted, free of charge, to any person obtaining a
// copy of data files and any associated documentation (the "Data Files") or
// software and any associated documentation (the "Software") to deal in the
// Data Files or Software without restriction, including without limitation
// the rights to use, copy, modify, merge, publish, distribute, and/or sell
// copies of the Data Files or Software, and to permit persons to whom the
// Data Files or Software are furnished to do so, provided that either (a)
// this copyright and permission notice appear with all copies of the Data
// Files or Software, or (b) this copyright and permission notice appear in
// associated Documentation.
//
// THE DATA FILES AND SOFTWARE ARE PROVIDED "AS IS", WITHOUT WARRANTY OF ANY
// KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
// MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT OF
// THIRD PARTY RIGHTS.
//
// IN NO EVENT SHALL THE COPYRIGHT HOLDER OR HOLDERS INCLUDED IN THIS NOTICE
// BE LIABLE FOR ANY CLAIM, OR ANY SPECIAL INDIRECT OR CONSEQUENTIAL DAMAGES,
// OR ANY DAMAGES WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS,
// WHETHER IN AN ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION,
// ARISING OUT OF OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THE DATA
// FILES OR SOFTWARE.
//
// Except as contained in this notice, the name of a copyright holder shall
// not be used in advertising or otherwise to promote the sale, use or other
// dealings in these Data Files or Software without prior written
// authorization of the copyright holder.

const std = @import("std");

const Interval = struct {
    first: u21,
    last: u21,
};

const double_width = [_]Interval{
    .{ .first = 0x1100, .last = 0x115F },
    .{ .first = 0x231A, .last = 0x231B },
    .{ .first = 0x2329, .last = 0x232A },
    .{ .first = 0x23E9, .last = 0x23EC },
    .{ .first = 0x23F0, .last = 0x23F0 },
    .{ .first = 0x23F3, .last = 0x23F3 },
    .{ .first = 0x25FD, .last = 0x25FE },
    .{ .first = 0x2614, .last = 0x2615 },
    .{ .first = 0x2630, .last = 0x2637 },
    .{ .first = 0x2648, .last = 0x2653 },
    .{ .first = 0x267F, .last = 0x267F },
    .{ .first = 0x268A, .last = 0x268F },
    .{ .first = 0x2693, .last = 0x2693 },
    .{ .first = 0x26A1, .last = 0x26A1 },
    .{ .first = 0x26AA, .last = 0x26AB },
    .{ .first = 0x26BD, .last = 0x26BE },
    .{ .first = 0x26C4, .last = 0x26C5 },
    .{ .first = 0x26CE, .last = 0x26CE },
    .{ .first = 0x26D4, .last = 0x26D4 },
    .{ .first = 0x26EA, .last = 0x26EA },
    .{ .first = 0x26F2, .last = 0x26F3 },
    .{ .first = 0x26F5, .last = 0x26F5 },
    .{ .first = 0x26FA, .last = 0x26FA },
    .{ .first = 0x26FD, .last = 0x26FD },
    .{ .first = 0x2705, .last = 0x2705 },
    .{ .first = 0x270A, .last = 0x270B },
    .{ .first = 0x2728, .last = 0x2728 },
    .{ .first = 0x274C, .last = 0x274C },
    .{ .first = 0x274E, .last = 0x274E },
    .{ .first = 0x2753, .last = 0x2755 },
    .{ .first = 0x2757, .last = 0x2757 },
    .{ .first = 0x2795, .last = 0x2797 },
    .{ .first = 0x27B0, .last = 0x27B0 },
    .{ .first = 0x27BF, .last = 0x27BF },
    .{ .first = 0x2B1B, .last = 0x2B1C },
    .{ .first = 0x2B50, .last = 0x2B50 },
    .{ .first = 0x2B55, .last = 0x2B55 },
    .{ .first = 0x2E80, .last = 0x2E99 },
    .{ .first = 0x2E9B, .last = 0x2EF3 },
    .{ .first = 0x2F00, .last = 0x2FD5 },
    .{ .first = 0x2FF0, .last = 0x303E },
    .{ .first = 0x3041, .last = 0x3096 },
    .{ .first = 0x3099, .last = 0x30FF },
    .{ .first = 0x3105, .last = 0x312F },
    .{ .first = 0x3131, .last = 0x318E },
    .{ .first = 0x3190, .last = 0x31E5 },
    .{ .first = 0x31EF, .last = 0x321E },
    .{ .first = 0x3220, .last = 0x3247 },
    .{ .first = 0x3250, .last = 0xA48C },
    .{ .first = 0xA490, .last = 0xA4C6 },
    .{ .first = 0xA960, .last = 0xA97C },
    .{ .first = 0xAC00, .last = 0xD7A3 },
    .{ .first = 0xF900, .last = 0xFAFF },
    .{ .first = 0xFE10, .last = 0xFE19 },
    .{ .first = 0xFE30, .last = 0xFE52 },
    .{ .first = 0xFE54, .last = 0xFE66 },
    .{ .first = 0xFE68, .last = 0xFE6B },
    .{ .first = 0xFF01, .last = 0xFF60 },
    .{ .first = 0xFFE0, .last = 0xFFE6 },
    .{ .first = 0x16FE0, .last = 0x16FE4 },
    .{ .first = 0x16FF0, .last = 0x16FF6 },
    .{ .first = 0x17000, .last = 0x18CDA },
    .{ .first = 0x18CFF, .last = 0x18D20 },
    .{ .first = 0x18D80, .last = 0x18DF2 },
    .{ .first = 0x18E00, .last = 0x19191 },
    .{ .first = 0x191A0, .last = 0x191D2 },
    .{ .first = 0x1AFF0, .last = 0x1AFF3 },
    .{ .first = 0x1AFF5, .last = 0x1AFFB },
    .{ .first = 0x1AFFD, .last = 0x1AFFE },
    .{ .first = 0x1B000, .last = 0x1B128 },
    .{ .first = 0x1B132, .last = 0x1B132 },
    .{ .first = 0x1B150, .last = 0x1B152 },
    .{ .first = 0x1B155, .last = 0x1B155 },
    .{ .first = 0x1B164, .last = 0x1B168 },
    .{ .first = 0x1B170, .last = 0x1B2FB },
    .{ .first = 0x1D300, .last = 0x1D356 },
    .{ .first = 0x1D360, .last = 0x1D376 },
    .{ .first = 0x1F004, .last = 0x1F004 },
    .{ .first = 0x1F0CF, .last = 0x1F0CF },
    .{ .first = 0x1F18E, .last = 0x1F18E },
    .{ .first = 0x1F191, .last = 0x1F19A },
    .{ .first = 0x1F1AE, .last = 0x1F1AE },
    .{ .first = 0x1F200, .last = 0x1F202 },
    .{ .first = 0x1F210, .last = 0x1F23B },
    .{ .first = 0x1F240, .last = 0x1F248 },
    .{ .first = 0x1F250, .last = 0x1F251 },
    .{ .first = 0x1F260, .last = 0x1F265 },
    .{ .first = 0x1F300, .last = 0x1F320 },
    .{ .first = 0x1F32D, .last = 0x1F335 },
    .{ .first = 0x1F337, .last = 0x1F37C },
    .{ .first = 0x1F37E, .last = 0x1F393 },
    .{ .first = 0x1F3A0, .last = 0x1F3CA },
    .{ .first = 0x1F3CF, .last = 0x1F3D3 },
    .{ .first = 0x1F3E0, .last = 0x1F3F0 },
    .{ .first = 0x1F3F4, .last = 0x1F3F4 },
    .{ .first = 0x1F3F8, .last = 0x1F43E },
    .{ .first = 0x1F440, .last = 0x1F440 },
    .{ .first = 0x1F442, .last = 0x1F4FC },
    .{ .first = 0x1F4FF, .last = 0x1F53D },
    .{ .first = 0x1F54B, .last = 0x1F54E },
    .{ .first = 0x1F550, .last = 0x1F567 },
    .{ .first = 0x1F57A, .last = 0x1F57A },
    .{ .first = 0x1F595, .last = 0x1F596 },
    .{ .first = 0x1F5A4, .last = 0x1F5A4 },
    .{ .first = 0x1F5FB, .last = 0x1F64F },
    .{ .first = 0x1F680, .last = 0x1F6C5 },
    .{ .first = 0x1F6CC, .last = 0x1F6CC },
    .{ .first = 0x1F6D0, .last = 0x1F6D2 },
    .{ .first = 0x1F6D5, .last = 0x1F6D9 },
    .{ .first = 0x1F6DC, .last = 0x1F6DF },
    .{ .first = 0x1F6EB, .last = 0x1F6EC },
    .{ .first = 0x1F6F4, .last = 0x1F6FC },
    .{ .first = 0x1F7DA, .last = 0x1F7DA },
    .{ .first = 0x1F7E0, .last = 0x1F7EB },
    .{ .first = 0x1F7F0, .last = 0x1F7F0 },
    .{ .first = 0x1F90C, .last = 0x1F93A },
    .{ .first = 0x1F93C, .last = 0x1F945 },
    .{ .first = 0x1F947, .last = 0x1F9FF },
    .{ .first = 0x1FA70, .last = 0x1FA7C },
    .{ .first = 0x1FA80, .last = 0x1FAC6 },
    .{ .first = 0x1FAC8, .last = 0x1FAC8 },
    .{ .first = 0x1FACC, .last = 0x1FADD },
    .{ .first = 0x1FADF, .last = 0x1FAEB },
    .{ .first = 0x1FAEF, .last = 0x1FAFA },
    .{ .first = 0x20000, .last = 0x2FFFD },
    .{ .first = 0x30000, .last = 0x3FFFD },
};

pub const Truncated = struct {
    content: []const u8,
    width: usize,
};

const LineBounds = struct {
    start: usize,
    end: usize,
};

pub fn getLineBounds(content: []const u8, offset: usize) LineBounds {
    var start = @min(offset, content.len);
    var end = start;
    
    while (start > 0 and content[start - 1] != '\n') {
        start -= 1;
    }
    
    while (end < content.len and content[end] != '\n') {
        end += 1;
    }
    return .{
        .start = start,
        .end = end,
    };
}

pub const VisualLines = struct {
    content: []const u8,
    columns: usize,
    next_start: ?usize = 0,

    const Line = struct {
        start: usize,
        end: usize,
        last: usize,
        wraps: bool,
    };

    pub fn init(content: []const u8, columns: usize) VisualLines {
        return .{ .content = content, .columns = @max(2, columns) };
    }

    pub fn next(self: *VisualLines) !?Line {
        const start = self.next_start orelse return null;
        var end = start;
        var width: usize = 0;
        var last = start;
        while (end < self.content.len and self.content[end] != '\n') {
            const len = std.unicode.utf8ByteSequenceLength(self.content[end]) catch return error.InvalidUtf8;
            if (len > self.content.len - end) return error.InvalidUtf8;
            const cp = std.unicode.utf8Decode(self.content[end..][0..len]) catch return error.InvalidUtf8;
            const cell_width = codepointWidth(cp);
            if (width + cell_width > self.columns) {
                self.next_start = end;
                return .{ .start = start, .end = end, .last = last, .wraps = true };
            }
            width += cell_width;
            last = end;
            end += len;
        }
        self.next_start = if (end < self.content.len) end + 1 else null;
        return .{ .start = start, .end = end, .last = last, .wraps = false };
    }
};

const VisualCursor = struct {
    row: usize,
    col: usize,
    previous: ?VisualLines.Line,
    next: ?VisualLines.Line,
};

pub fn visualCursor(content: []const u8, offset: usize, columns: usize) !VisualCursor {
    const cursor = @min(offset, content.len);
    var lines = VisualLines.init(content, columns);
    var row: usize = 0;
    var previous: ?VisualLines.Line = null;
    while (try lines.next()) |line| : (row += 1) {
        // An offset at a soft wrap is the first character of the next screen row.
        if (cursor < line.end or (cursor == line.end and !line.wraps)) {
            return .{
                .row = row,
                .col = try displayWidth(content[line.start..cursor]),
                .previous = previous,
                .next = try lines.next(),
            };
        }
        previous = line;
    }
    unreachable;
}

pub fn moveVertical(content: []const u8, offset: usize, down: bool, columns: usize) !usize {
    const cursor = try visualCursor(content, offset, columns);
    const target = (if (down) cursor.next else cursor.previous) orelse return @min(offset, content.len);
    const prefix = try truncate(content[target.start..target.end], cursor.col);
    const position = target.start + prefix.content.len;
    // Stop on the target row even when its final character is short of the desired column.
    return if (target.wraps and position == target.end) target.last else position;
}

pub fn codepointWidth(cp: u21) usize {
    var left: usize = 0;
    var right: usize = double_width.len;
    while (left < right) {        
        const mid: usize = left + (right - left) / 2;
        const interval = double_width[mid];
        if (cp < interval.first) {
            right = mid;
        } else if (cp > interval.last) {
            left = mid + 1;
        } else {
            return 2;
        }
    }
    return 1;
}

pub fn displayWidth(text: []const u8) !usize {
    const view = try std.unicode.Utf8View.init(text);
    var iter = view.iterator();
    var width: usize = 0;
    
    while (iter.nextCodepoint()) |cp| {
        width += codepointWidth(cp);
    }
    return width;
}

pub fn truncate(text: []const u8, maxWidth: usize) !Truncated {
    const view = try std.unicode.Utf8View.init(text);
    var iter = view.iterator();
    var width: usize = 0;
    var byteEnd:usize = 0;
    
    while (iter.nextCodepoint()) |cp| {
        const cpWidth = codepointWidth(cp);
        if (width + cpWidth > maxWidth) {
            break;
        }
        width += cpWidth;
        byteEnd = iter.i;
    }
    return .{
        .content = text[0..byteEnd],
        .width = width,
    };
}
const ClippedColumns = struct {
    content: []const u8,
    offset: usize,
};

pub fn clipColumns(content: []const u8, skip: usize, count: usize) !ClippedColumns {
    const view = try std.unicode.Utf8View.init(content);
    var iter = view.iterator();
    var col: usize = 0;
    while (col < skip) {
        const cp = iter.nextCodepoint() orelse return .{ .content = "", .offset = 0 };
        col += codepointWidth(cp);
    }

    const start = iter.i;
    const offset = col - skip;
    var end = start;
    while (iter.nextCodepoint()) |cp| {
        col += codepointWidth(cp);
        if (col - skip > count) break;
        end = iter.i;
    }
    // If the left cut lands inside a wide character, leave that cell blank.
    return .{ .content = content[start..end], .offset = offset };
}