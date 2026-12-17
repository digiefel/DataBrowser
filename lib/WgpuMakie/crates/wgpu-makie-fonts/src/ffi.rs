//! The C functions that Julia calls with `ccall`. A face is an opaque pointer from
//! [`wmf_font_open`], valid until [`wmf_font_close`]. Every function that fills a buffer takes the
//! buffer's capacity and returns the length it needs, so the caller can grow the buffer and call
//! again.

use crate::{
    face_count, render_path, BitmapBox, FaceMetrics, FaceName, Font, GlyphMetrics, PathCommand,
};
use std::slice;

/// The command codes of an outline in [`wmf_glyph_outline`] and [`wmf_render_path`], with the
/// number of points each command takes: move 1, line 1, quadratic curve 2, cubic curve 3, close 0.
const MOVE: u8 = 0;
const LINE: u8 = 1;
const QUAD: u8 = 2;
const CUBIC: u8 = 3;
const CLOSE: u8 = 4;

unsafe fn bytes<'a>(ptr: *const u8, len: usize) -> &'a [u8] {
    if len == 0 {
        &[]
    } else {
        slice::from_raw_parts(ptr, len)
    }
}

unsafe fn bytes_mut<'a>(ptr: *mut u8, len: usize) -> &'a mut [u8] {
    if len == 0 {
        &mut []
    } else {
        slice::from_raw_parts_mut(ptr, len)
    }
}

/// The number of faces in the font file of `len` bytes at `data`, 0 when it is not a font.
///
/// # Safety
/// `data` must point to `len` readable bytes.
#[no_mangle]
pub unsafe extern "C" fn wmf_face_count(data: *const u8, len: usize) -> u32 {
    face_count(bytes(data, len))
}

/// Opens face `index` of the font file of `len` bytes at `data`; null when there is no such face.
///
/// # Safety
/// `data` must point to `len` readable bytes that stay alive and unchanged until
/// [`wmf_font_close`]: the face reads them in place.
#[no_mangle]
pub unsafe extern "C" fn wmf_font_open(
    data: *const u8,
    len: usize,
    index: u32,
) -> *mut Font<'static> {
    match Font::new(bytes(data, len), index) {
        Some(font) => Box::into_raw(Box::new(font)),
        None => std::ptr::null_mut(),
    }
}

/// Closes a face from [`wmf_font_open`]; null is ignored.
///
/// # Safety
/// `font` must come from [`wmf_font_open`] and must not be used afterwards.
#[no_mangle]
pub unsafe extern "C" fn wmf_font_close(font: *mut Font<'static>) {
    if !font.is_null() {
        drop(Box::from_raw(font));
    }
}

/// Writes the metrics of the face to `out`.
///
/// # Safety
/// `font` must be an open face and `out` a writable [`FaceMetrics`].
#[no_mangle]
pub unsafe extern "C" fn wmf_face_metrics(font: *const Font<'static>, out: *mut FaceMetrics) {
    *out = (*font).metrics();
}

/// Writes the family name (`which` 0) or the style name (`which` 1) of the face as UTF-8 into
/// `buf`, without a terminating zero, and returns its length in bytes; it writes nothing when the
/// length exceeds `cap`.
///
/// # Safety
/// `font` must be an open face and `buf` must point to `cap` writable bytes.
#[no_mangle]
pub unsafe extern "C" fn wmf_face_name(
    font: *const Font<'static>,
    which: u32,
    buf: *mut u8,
    cap: usize,
) -> usize {
    let name = (*font).name(if which == 0 {
        FaceName::Family
    } else {
        FaceName::Style
    });
    if name.len() <= cap {
        bytes_mut(buf, cap)[..name.len()].copy_from_slice(name.as_bytes());
    }
    name.len()
}

/// The glyph of the Unicode character `ch`, 0 when the face has none.
///
/// # Safety
/// `font` must be an open face.
#[no_mangle]
pub unsafe extern "C" fn wmf_glyph_index(font: *const Font<'static>, ch: u32) -> u32 {
    (*font).glyph_index(ch)
}

/// Writes the metrics of `glyph` in font units to `out`; returns false, writing nothing, when the
/// face has no such glyph.
///
/// # Safety
/// `font` must be an open face and `out` a writable [`GlyphMetrics`].
#[no_mangle]
pub unsafe extern "C" fn wmf_glyph_metrics(
    font: *const Font<'static>,
    glyph: u32,
    out: *mut GlyphMetrics,
) -> bool {
    match (*font).glyph_metrics(glyph) {
        Some(m) => {
            *out = m;
            true
        }
        None => false,
    }
}

/// Writes the outline of `glyph` in font units, y up: one command code per command into
/// `commands` and two coordinates per point into `points` (see the codes above). Returns the
/// number of commands, and sets `n_points` to the number of points; it writes nothing when either
/// exceeds its capacity. Returns 0 when the face has no such glyph or the glyph has no outline.
///
/// # Safety
/// `font` must be an open face, `commands` must point to `commands_cap` writable bytes, `points`
/// to `2 * points_cap` writable floats, and `n_points` to a writable integer.
#[no_mangle]
pub unsafe extern "C" fn wmf_glyph_outline(
    font: *const Font<'static>,
    glyph: u32,
    commands: *mut u8,
    commands_cap: usize,
    points: *mut f32,
    points_cap: usize,
    n_points: *mut usize,
) -> usize {
    let outline = (*font).outline(glyph).unwrap_or_default();
    let mut codes = Vec::with_capacity(outline.len());
    let mut coords = Vec::with_capacity(outline.len() * 2);
    for c in &outline {
        let (code, pts): (u8, &[[f32; 2]]) = match c {
            PathCommand::MoveTo(a) => (MOVE, slice::from_ref(a)),
            PathCommand::LineTo(a) => (LINE, slice::from_ref(a)),
            PathCommand::QuadTo(c0, a) => {
                codes.push(QUAD);
                coords.extend_from_slice(&[c0[0], c0[1], a[0], a[1]]);
                continue;
            }
            PathCommand::CurveTo(c0, c1, a) => {
                codes.push(CUBIC);
                coords.extend_from_slice(&[c0[0], c0[1], c1[0], c1[1], a[0], a[1]]);
                continue;
            }
            PathCommand::Close => (CLOSE, &[]),
        };
        codes.push(code);
        for p in pts {
            coords.extend_from_slice(p);
        }
    }
    *n_points = coords.len() / 2;
    if codes.len() <= commands_cap && coords.len() / 2 <= points_cap {
        bytes_mut(commands, commands_cap)[..codes.len()].copy_from_slice(&codes);
        if !coords.is_empty() {
            slice::from_raw_parts_mut(points, 2 * points_cap)[..coords.len()]
                .copy_from_slice(&coords);
        }
    }
    codes.len()
}

/// Writes to `out` the bitmap box of `glyph` drawn at `pixel_size` pixels per em; returns false
/// when the face has no such glyph.
///
/// # Safety
/// `font` must be an open face and `out` a writable [`BitmapBox`].
#[no_mangle]
pub unsafe extern "C" fn wmf_glyph_bitmap_box(
    font: *const Font<'static>,
    glyph: u32,
    pixel_size: u32,
    out: *mut BitmapBox,
) -> bool {
    match (*font).glyph_bitmap_box(glyph, pixel_size) {
        Some(b) => {
            *out = b;
            true
        }
        None => false,
    }
}

/// Draws `glyph` at `pixel_size` pixels per em into `buf`, one byte of coverage per pixel, row by
/// row from the top, and writes its bitmap box to `out`. Returns false, drawing nothing, when the
/// face has no such glyph or `cap` is smaller than the bitmap.
///
/// # Safety
/// `font` must be an open face, `buf` must point to `cap` writable bytes, and `out` must be a
/// writable [`BitmapBox`].
#[no_mangle]
pub unsafe extern "C" fn wmf_render_glyph(
    font: *const Font<'static>,
    glyph: u32,
    pixel_size: u32,
    buf: *mut u8,
    cap: usize,
    out: *mut BitmapBox,
) -> bool {
    match (*font).render_glyph(glyph, pixel_size, bytes_mut(buf, cap)) {
        Some(b) => {
            *out = b;
            true
        }
        None => false,
    }
}

/// Fills a path into a `width` by `rows` bitmap in `buf`, one byte of coverage per pixel, row by
/// row from the top. The path is given as in [`wmf_glyph_outline`], in pixels, y up, with the
/// origin at the bottom left of the bitmap. Returns false when the commands need more points than
/// given or `buf` is smaller than the bitmap.
///
/// # Safety
/// `commands` must point to `n_commands` readable bytes, `points` to `2 * n_points` readable
/// floats, and `buf` to `width * rows` writable bytes.
#[no_mangle]
pub unsafe extern "C" fn wmf_render_path(
    commands: *const u8,
    n_commands: usize,
    points: *const f32,
    n_points: usize,
    width: u32,
    rows: u32,
    buf: *mut u8,
) -> bool {
    let codes = bytes(commands, n_commands);
    let coords: &[f32] = if n_points == 0 {
        &[]
    } else {
        slice::from_raw_parts(points, 2 * n_points)
    };
    let mut path = Vec::with_capacity(codes.len());
    let mut i = 0;
    let mut take = |n: usize| -> Option<Vec<[f32; 2]>> {
        let pts = coords.get(2 * i..2 * (i + n))?;
        i += n;
        Some(pts.chunks(2).map(|p| [p[0], p[1]]).collect())
    };
    for &code in codes {
        let command = match code {
            MOVE => take(1).map(|p| PathCommand::MoveTo(p[0])),
            LINE => take(1).map(|p| PathCommand::LineTo(p[0])),
            QUAD => take(2).map(|p| PathCommand::QuadTo(p[0], p[1])),
            CUBIC => take(3).map(|p| PathCommand::CurveTo(p[0], p[1], p[2])),
            CLOSE => Some(PathCommand::Close),
            _ => None,
        };
        match command {
            Some(c) => path.push(c),
            None => return false,
        }
    }
    let n = width as usize * rows as usize;
    render_path(&path, width, rows, bytes_mut(buf, n)).is_some()
}
