//! Fonts for Makie's text: reading font files, measuring glyphs, and drawing glyphs and paths into
//! coverage bitmaps. Julia calls this crate through the C functions in [`ffi`], and the viewer links
//! it as a Rust library, so both sides measure and draw glyphs with the same code.
//!
//! The results follow FreeType, which Makie used before: the same face metrics, glyph metrics in
//! font units, and glyph bitmaps of the same size and position, so Makie's layout and its texture
//! atlas keep their numbers. The crates underneath are the ones egui already compiles into the
//! viewer: skrifa reads fonts and hints outlines, and vello_cpu fills paths.

pub mod ffi;

use skrifa::instance::{LocationRef, Size};
use skrifa::outline::{DrawSettings, HintingInstance, HintingOptions, OutlinePen};
use skrifa::raw::{FileRef, TableProvider};
use skrifa::{FontRef, GlyphId, MetadataProvider};
use vello_cpu::kurbo::{Affine, BezPath};
use vello_cpu::peniko::Fill;
use vello_cpu::{Pixmap, RenderContext, Resources};

/// One face of a font file: the file's bytes and the index of the face in it.
///
/// A file holds one face, or several when it is a collection (`.ttc`). The face borrows the bytes,
/// so a caller that memory-maps the file pays no copy.
#[derive(Clone)]
pub struct Font<'a> {
    font: FontRef<'a>,
}

/// The metrics of a face in font units, with the meaning that FreeType gives them in `FT_FaceRec`.
#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct FaceMetrics {
    /// The size of the em square: the font units in one em.
    pub units_per_em: u16,
    /// The distance from the baseline to the top of the line, positive upwards.
    pub ascender: i16,
    /// The distance from the baseline to the bottom of the line, negative below the baseline.
    pub descender: i16,
    /// The distance between two baselines.
    pub height: i16,
    /// The number of glyphs in the face.
    pub num_glyphs: u32,
}

/// The metrics of one glyph in font units, with the meaning of FreeType's `FT_Glyph_Metrics` for a
/// glyph loaded unscaled. The ink box is the control box of the outline: the smallest box around
/// all of its points, off-curve points included.
#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct GlyphMetrics {
    /// The width of the ink box.
    pub width: i32,
    /// The height of the ink box.
    pub height: i32,
    /// The distance from the origin to the left edge of the ink box.
    pub hori_bearing_x: i32,
    /// The distance from the baseline to the top edge of the ink box.
    pub hori_bearing_y: i32,
    /// The distance from this glyph's origin to the next one's on a horizontal line.
    pub hori_advance: i32,
    /// The distance from the vertical origin to the left edge of the ink box.
    pub vert_bearing_x: i32,
    /// The distance from the vertical origin to the top edge of the ink box.
    pub vert_bearing_y: i32,
    /// The distance from this glyph's origin to the next one's on a vertical line.
    pub vert_advance: i32,
}

/// Where a glyph's bitmap lies, in whole pixels, with the meaning of FreeType's `bitmap_left` and
/// `bitmap_top`: `left` is the distance from the origin to the bitmap's left column, and `top` the
/// distance from the baseline up to its top row.
#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct BitmapBox {
    pub width: u32,
    pub rows: u32,
    pub left: i32,
    pub top: i32,
}

/// One command of a path, with its points in the same units as the path.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum PathCommand {
    MoveTo([f32; 2]),
    LineTo([f32; 2]),
    QuadTo([f32; 2], [f32; 2]),
    CurveTo([f32; 2], [f32; 2], [f32; 2]),
    Close,
}

/// Which name of a face to read from its `name` table.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum FaceName {
    Family,
    Style,
}

/// The number of faces in a font file, 0 when the bytes are not a font.
pub fn face_count(data: &[u8]) -> u32 {
    match FileRef::new(data) {
        Ok(FileRef::Font(_)) => 1,
        Ok(FileRef::Collection(c)) => c.len(),
        Err(_) => 0,
    }
}

impl<'a> Font<'a> {
    /// Reads face `index` of the font file `data`; `None` when the bytes hold no such face.
    pub fn new(data: &'a [u8], index: u32) -> Option<Self> {
        let font = FontRef::from_index(data, index).ok()?;
        // Every function below needs the head table, for the units per em.
        font.head().ok()?;
        Some(Font { font })
    }

    /// The metrics of the face. Like FreeType, it takes the line metrics from the OS/2 table when
    /// the font asks for them (USE_TYPO_METRICS), else from the hhea table, and from OS/2 again
    /// when hhea gives zeros.
    pub fn metrics(&self) -> FaceMetrics {
        let units_per_em = self.font.head().map(|h| h.units_per_em()).unwrap_or(1000);
        let num_glyphs = self.font.maxp().map(|m| m.num_glyphs() as u32).unwrap_or(0);
        let os2 = self.font.os2().ok();
        let typo = os2.as_ref().map(|o| {
            (
                o.s_typo_ascender(),
                o.s_typo_descender(),
                o.s_typo_line_gap(),
            )
        });
        let use_typo = os2
            .as_ref()
            .is_some_and(|o| o.fs_selection().bits() & 128 != 0);
        let (hhea_asc, hhea_desc, hhea_gap) = self
            .font
            .hhea()
            .map(|h| {
                (
                    h.ascender().to_i16(),
                    h.descender().to_i16(),
                    h.line_gap().to_i16(),
                )
            })
            .unwrap_or((0, 0, 0));
        let (ascender, descender, height) = match (use_typo, typo) {
            (true, Some((a, d, g))) => (a, d, a - d + g),
            _ if hhea_asc != 0 || hhea_desc != 0 => {
                (hhea_asc, hhea_desc, hhea_asc - hhea_desc + hhea_gap)
            }
            _ => match (typo, os2.as_ref()) {
                (Some((a, d, g)), _) if a != 0 || d != 0 => (a, d, a - d + g),
                (_, Some(o)) => {
                    let (a, d) = (o.us_win_ascent() as i16, -(o.us_win_descent() as i16));
                    (a, d, a - d)
                }
                _ => (hhea_asc, hhea_desc, hhea_asc - hhea_desc + hhea_gap),
            },
        };
        FaceMetrics {
            units_per_em,
            ascender,
            descender,
            height,
            num_glyphs,
        }
    }

    /// The family or style name of the face, chosen as FreeType chooses it: the typographic names
    /// (name ids 16 and 17) when the font sets the WWS flag or has no WWS names (ids 21 and 22),
    /// else the WWS names, and the legacy names (ids 1 and 2) when neither exists.
    pub fn name(&self, which: FaceName) -> String {
        let wws_flag = self
            .font
            .os2()
            .is_ok_and(|o| o.fs_selection().bits() & 256 != 0);
        let ids: &[u16] = match (which, wws_flag) {
            (FaceName::Family, true) => &[16, 1],
            (FaceName::Family, false) => &[21, 16, 1],
            (FaceName::Style, true) => &[17, 2],
            (FaceName::Style, false) => &[22, 17, 2],
        };
        ids.iter()
            .find_map(|&id| self.name_string(id))
            .unwrap_or_default()
    }

    /// The string with name id `id`, preferring an English Windows record, then a Macintosh
    /// record, then any Unicode record, as FreeType does.
    fn name_string(&self, id: u16) -> Option<String> {
        let name = self.font.name().ok()?;
        let records = name.name_record();
        let mut win = None;
        let mut win_english = false;
        let mut apple_english = None;
        let mut apple_roman = None;
        let mut unicode = None;
        for (i, rec) in records.iter().enumerate() {
            if rec.name_id().to_u16() != id || rec.length() == 0 {
                continue;
            }
            match rec.platform_id() {
                0 | 2 => unicode = Some(i),
                1 if rec.language_id() == 0 => apple_english = Some(i),
                1 if rec.encoding_id() == 0 => apple_roman = Some(i),
                3 if win.is_none() || rec.language_id() & 0x3FF == 0x009 => {
                    if matches!(rec.encoding_id(), 0 | 1 | 10) {
                        win_english = rec.language_id() & 0x3FF == 0x009;
                        win = Some(i);
                    }
                }
                _ => {}
            }
        }
        let apple = apple_english.or(apple_roman);
        let chosen = match (win, apple) {
            (Some(w), None) => Some(w),
            (Some(w), Some(_)) if win_english => Some(w),
            (_, Some(a)) => Some(a),
            (None, None) => unicode,
        }?;
        let s = records[chosen].string(name.string_data()).ok()?;
        Some(s.chars().collect())
    }

    /// The glyph that the face's Unicode character map gives for `ch`, 0 when it has none.
    pub fn glyph_index(&self, ch: u32) -> u32 {
        self.font.charmap().map(ch).map_or(0, |g| g.to_u32())
    }

    /// The metrics of `glyph` in font units; `None` when the face has no such glyph.
    pub fn glyph_metrics(&self, glyph: u32) -> Option<GlyphMetrics> {
        let gid = GlyphId::new(glyph);
        let outline = self.font.outline_glyphs().get(gid)?;
        let mut bounds = ControlBox::default();
        outline
            .draw(
                DrawSettings::unhinted(Size::unscaled(), LocationRef::default()),
                &mut bounds,
            )
            .ok()?;
        let [x_min, y_min, x_max, y_max] = bounds.rounded();
        let hmtx = self.font.hmtx().ok();
        let hori_advance = hmtx.and_then(|h| h.advance(gid)).unwrap_or(0) as i32;
        let height = y_max - y_min;
        let is_cff = !self.font.table_data(skrifa::Tag::new(b"glyf")).is_some();
        let vertical = self
            .font
            .vmtx()
            .ok()
            .filter(|_| {
                self.font
                    .vhea()
                    .is_ok_and(|v| v.number_of_long_ver_metrics() > 0)
            })
            .and_then(|v| Some((v.side_bearing(gid)? as i32, v.advance(gid)? as i32)));
        let (vert_bearing_x, vert_bearing_y, vert_advance) = match vertical {
            Some((top, advance)) => (x_min - hori_advance / 2, top, advance),
            None => {
                let advance = match self.font.os2() {
                    Ok(o) => o.s_typo_ascender() as i32 - o.s_typo_descender() as i32,
                    Err(_) => {
                        let m = self.metrics();
                        m.ascender as i32 - m.descender as i32
                    }
                };
                // FreeType makes up the vertical bearings for TrueType outlines and leaves them
                // zero for CFF outlines.
                if is_cff {
                    (0, 0, advance)
                } else {
                    (x_min - hori_advance / 2, (advance - height) / 2, advance)
                }
            }
        };
        Some(GlyphMetrics {
            width: x_max - x_min,
            height,
            hori_bearing_x: x_min,
            hori_bearing_y: y_max,
            hori_advance,
            vert_bearing_x,
            vert_bearing_y,
            vert_advance,
        })
    }

    /// The outline of `glyph` in font units, y up; `None` when the face has no such glyph.
    pub fn outline(&self, glyph: u32) -> Option<Vec<PathCommand>> {
        let outline = self.font.outline_glyphs().get(GlyphId::new(glyph))?;
        let mut pen = Commands::default();
        outline
            .draw(
                DrawSettings::unhinted(Size::unscaled(), LocationRef::default()),
                &mut pen,
            )
            .ok()?;
        Some(pen.0)
    }

    /// The outline of `glyph` at `pixel_size` pixels per em, hinted as FreeType hints a glyph
    /// loaded with its default flags, in pixels, y up.
    fn hinted_outline(&self, glyph: u32, pixel_size: u32) -> Option<Vec<PathCommand>> {
        let outlines = self.font.outline_glyphs();
        let outline = outlines.get(GlyphId::new(glyph))?;
        let size = Size::new(pixel_size as f32);
        let mut pen = Commands::default();
        let hinted = HintingInstance::new(
            &outlines,
            size,
            LocationRef::default(),
            HintingOptions::default(),
        )
        .ok()
        .and_then(|instance| {
            outline
                .draw(DrawSettings::hinted(&instance, false), &mut pen)
                .ok()
        });
        if hinted.is_none() {
            pen.0.clear();
            outline
                .draw(
                    DrawSettings::unhinted(size, LocationRef::default()),
                    &mut pen,
                )
                .ok()?;
        }
        Some(pen.0)
    }

    /// The bitmap that [`Font::render_glyph`] draws for `glyph` at `pixel_size` pixels per em, and
    /// where it lies: the hinted outline's control box, widened to whole pixels as FreeType does.
    pub fn glyph_bitmap_box(&self, glyph: u32, pixel_size: u32) -> Option<BitmapBox> {
        let commands = self.hinted_outline(glyph, pixel_size)?;
        Some(bitmap_box(&commands))
    }

    /// Draws `glyph` at `pixel_size` pixels per em into `out`, one byte of coverage per pixel,
    /// row by row from the top, and returns where the bitmap lies. `out` must hold
    /// `width * rows` bytes of the box that [`Font::glyph_bitmap_box`] gives.
    pub fn render_glyph(&self, glyph: u32, pixel_size: u32, out: &mut [u8]) -> Option<BitmapBox> {
        let commands = self.hinted_outline(glyph, pixel_size)?;
        let bbox = bitmap_box(&commands);
        if out.len() < (bbox.width * bbox.rows) as usize {
            return None;
        }
        // From pixels with y up and the origin at the glyph's origin to the bitmap's pixels.
        let to_bitmap = Affine::new([1.0, 0.0, 0.0, -1.0, -bbox.left as f64, bbox.top as f64]);
        fill(&commands, to_bitmap, bbox.width, bbox.rows, out)?;
        Some(bbox)
    }
}

/// Fills `commands`, given in pixels with y up and the origin at the bottom left of the bitmap,
/// into a `width` by `rows` bitmap: one byte of coverage per pixel, row by row from the top, as
/// FreeType's `FT_Outline_Get_Bitmap` draws into a bitmap with a positive pitch. `out` must hold
/// `width * rows` bytes; the function returns `None` when it does not.
pub fn render_path(commands: &[PathCommand], width: u32, rows: u32, out: &mut [u8]) -> Option<()> {
    let to_bitmap = Affine::new([1.0, 0.0, 0.0, -1.0, 0.0, rows as f64]);
    fill(commands, to_bitmap, width, rows, out)
}

fn fill(
    commands: &[PathCommand],
    transform: Affine,
    width: u32,
    rows: u32,
    out: &mut [u8],
) -> Option<()> {
    let n = (width * rows) as usize;
    let out = out.get_mut(..n)?;
    if n == 0 {
        return Some(());
    }
    let (w, h) = (u16::try_from(width).ok()?, u16::try_from(rows).ok()?);
    let mut ctx = RenderContext::new(w, h);
    ctx.set_fill_rule(Fill::NonZero);
    ctx.set_paint(vello_cpu::color::palette::css::BLACK);
    ctx.set_transform(transform);
    ctx.fill_path(&bez_path(commands));
    ctx.flush();
    let mut pixmap = Pixmap::new(w, h);
    ctx.render(&mut pixmap, &mut Resources::new());
    for (o, p) in out.iter_mut().zip(pixmap.data()) {
        *o = p.a;
    }
    Some(())
}

fn bez_path(commands: &[PathCommand]) -> BezPath {
    let mut path = BezPath::new();
    let p = |q: [f32; 2]| (q[0] as f64, q[1] as f64);
    for c in commands {
        match *c {
            PathCommand::MoveTo(a) => path.move_to(p(a)),
            PathCommand::LineTo(a) => path.line_to(p(a)),
            PathCommand::QuadTo(c0, a) => path.quad_to(p(c0), p(a)),
            PathCommand::CurveTo(c0, c1, a) => path.curve_to(p(c0), p(c1), p(a)),
            PathCommand::Close => path.close_path(),
        }
    }
    path
}

/// The bitmap box of an outline in pixels, as FreeType's `ft_glyphslot_preset_bitmap` computes it
/// for anti-aliased rendering: the control box in 26.6 fixed point, with its lower edges floored
/// and its upper edges raised to whole pixels.
fn bitmap_box(commands: &[PathCommand]) -> BitmapBox {
    let mut bounds = ControlBox::default();
    for c in commands {
        bounds.add_command(c);
    }
    let Some([x0, y0, x1, y1]) = bounds.bounds else {
        return BitmapBox::default();
    };
    let fixed = |v: f32| (v * 64.0).round() as i64;
    let (x0, y0, x1, y1) = (fixed(x0), fixed(y0), fixed(x1), fixed(y1));
    let left = x0 >> 6;
    let bottom = y0 >> 6;
    let right = (x1 + 63) >> 6;
    let top = (y1 + 63) >> 6;
    BitmapBox {
        width: (right - left) as u32,
        rows: (top - bottom) as u32,
        left: left as i32,
        top: top as i32,
    }
}

/// A pen that keeps the commands it receives.
#[derive(Default)]
struct Commands(Vec<PathCommand>);

impl OutlinePen for Commands {
    fn move_to(&mut self, x: f32, y: f32) {
        self.0.push(PathCommand::MoveTo([x, y]));
    }
    fn line_to(&mut self, x: f32, y: f32) {
        self.0.push(PathCommand::LineTo([x, y]));
    }
    fn quad_to(&mut self, cx0: f32, cy0: f32, x: f32, y: f32) {
        self.0.push(PathCommand::QuadTo([cx0, cy0], [x, y]));
    }
    fn curve_to(&mut self, cx0: f32, cy0: f32, cx1: f32, cy1: f32, x: f32, y: f32) {
        self.0
            .push(PathCommand::CurveTo([cx0, cy0], [cx1, cy1], [x, y]));
    }
    fn close(&mut self) {
        self.0.push(PathCommand::Close);
    }
}

/// A pen that keeps the control box of the points it receives: `[x_min, y_min, x_max, y_max]`.
#[derive(Default)]
struct ControlBox {
    bounds: Option<[f32; 4]>,
}

impl ControlBox {
    fn add(&mut self, x: f32, y: f32) {
        let b = self.bounds.get_or_insert([x, y, x, y]);
        *b = [b[0].min(x), b[1].min(y), b[2].max(x), b[3].max(y)];
    }

    fn add_command(&mut self, c: &PathCommand) {
        match *c {
            PathCommand::MoveTo(a) | PathCommand::LineTo(a) => self.add(a[0], a[1]),
            PathCommand::QuadTo(c0, a) => {
                self.add(c0[0], c0[1]);
                self.add(a[0], a[1]);
            }
            PathCommand::CurveTo(c0, c1, a) => {
                self.add(c0[0], c0[1]);
                self.add(c1[0], c1[1]);
                self.add(a[0], a[1]);
            }
            PathCommand::Close => {}
        }
    }

    /// The box in whole font units; an empty outline has the box zero.
    fn rounded(&self) -> [i32; 4] {
        self.bounds.map_or([0; 4], |b| {
            [
                b[0].floor() as i32,
                b[1].floor() as i32,
                b[2].ceil() as i32,
                b[3].ceil() as i32,
            ]
        })
    }
}

impl OutlinePen for ControlBox {
    fn move_to(&mut self, x: f32, y: f32) {
        self.add(x, y);
    }
    fn line_to(&mut self, x: f32, y: f32) {
        self.add(x, y);
    }
    fn quad_to(&mut self, cx0: f32, cy0: f32, x: f32, y: f32) {
        self.add(cx0, cy0);
        self.add(x, y);
    }
    fn curve_to(&mut self, cx0: f32, cy0: f32, cx1: f32, cy1: f32, x: f32, y: f32) {
        self.add(cx0, cy0);
        self.add(cx1, cy1);
        self.add(x, y);
    }
    fn close(&mut self) {}
}
