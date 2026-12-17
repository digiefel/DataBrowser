//! Compares this crate with FreeType, which Makie used before, on system fonts: face metrics and
//! names, character maps and glyph metrics must be identical, and glyph bitmaps must have the same
//! box and differ only at curved edges. The one exception seen in 36 fonts is a glyph of Noto Emoji,
//! whose bitmap has one row more: Noto Emoji has no hints of its own, and skrifa's automatic hinter
//! moves one edge across a pixel boundary where FreeType's does not.
//!
//! The fonts are the files listed in the environment variable `WGPU_MAKIE_TEST_FONTS`, separated
//! by `:`, or else the usual system fonts that exist on this machine.

use freetype::face::LoadFlag;
use freetype::Library;
use wgpu_makie_fonts::{FaceName, Font};

/// Makie draws each glyph of its texture atlas at 64 pixels per em, five times larger.
const PIXEL_SIZE: u32 = 320;

fn test_fonts() -> Vec<String> {
    if let Ok(list) = std::env::var("WGPU_MAKIE_TEST_FONTS") {
        return list.split(':').map(String::from).collect();
    }
    let candidates = [
        "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
        "/usr/share/fonts/truetype/dejavu/DejaVuSerif-Bold.ttf",
        "/usr/share/fonts/opentype/inter/Inter-Thin.otf",
        "/System/Library/Fonts/Supplemental/Arial.ttf",
        "/System/Library/Fonts/Supplemental/Times New Roman.ttf",
        "/System/Library/Fonts/Supplemental/Courier New.ttf",
        "/System/Library/Fonts/Supplemental/STIXTwoText-Italic.ttf",
    ];
    let found: Vec<String> = candidates
        .iter()
        .filter(|p| std::path::Path::new(p).is_file())
        .map(|p| p.to_string())
        .collect();
    assert!(
        !found.is_empty(),
        "No test font found; list some in WGPU_MAKIE_TEST_FONTS."
    );
    found
}

#[test]
fn matches_freetype() {
    let library = Library::init().unwrap();
    for path in test_fonts() {
        let data = std::fs::read(&path).unwrap();
        let font = Font::new(&data, 0).unwrap();
        let face = library.new_face(&path, 0).unwrap();

        let m = font.metrics();
        let raw = face.raw();
        assert_eq!(
            (
                m.units_per_em,
                m.ascender,
                m.descender,
                m.height,
                m.num_glyphs as i64
            ),
            (
                raw.units_per_EM,
                face.ascender(),
                face.descender(),
                face.height(),
                face.num_glyphs()
            ),
            "face metrics of {path}"
        );
        assert_eq!(
            Some(font.name(FaceName::Family)),
            face.family_name(),
            "family of {path}"
        );
        assert_eq!(
            Some(font.name(FaceName::Style)),
            face.style_name(),
            "style of {path}"
        );

        for ch in (0..0x30000u32).filter(|c| !(0xD800..0xE000).contains(c)) {
            let theirs = face.get_char_index(ch as usize).unwrap_or(0);
            assert_eq!(
                font.glyph_index(ch),
                theirs,
                "glyph of U+{ch:04X} in {path}"
            );
        }

        let (mut pixels, mut flipped, mut drawn, mut moved) = (0usize, 0usize, 0usize, 0usize);
        let step = (m.num_glyphs / 300).max(1);
        for glyph in 0..m.num_glyphs {
            face.load_glyph(glyph, LoadFlag::NO_SCALE).unwrap();
            let fm = face.glyph().metrics();
            let ours = font.glyph_metrics(glyph).unwrap();
            assert_eq!(
                [
                    ours.width,
                    ours.height,
                    ours.hori_bearing_x,
                    ours.hori_bearing_y,
                    ours.hori_advance
                ],
                [
                    fm.width,
                    fm.height,
                    fm.horiBearingX,
                    fm.horiBearingY,
                    fm.horiAdvance
                ]
                .map(|v| v as i32),
                "metrics of glyph {glyph} in {path}"
            );

            if glyph % step != 0 {
                continue;
            }
            face.set_pixel_sizes(PIXEL_SIZE, PIXEL_SIZE).unwrap();
            face.load_glyph(glyph, LoadFlag::RENDER).unwrap();
            let slot = face.glyph();
            let bitmap = slot.bitmap();
            let bbox = font.glyph_bitmap_box(glyph, PIXEL_SIZE).unwrap();
            let edges =
                |left: i32, top: i32, width: i32, rows: i32| [left, top, left + width, top - rows];
            let ours_box = edges(bbox.left, bbox.top, bbox.width as i32, bbox.rows as i32);
            let theirs_box = edges(
                slot.bitmap_left(),
                slot.bitmap_top(),
                bitmap.width(),
                bitmap.rows(),
            );
            drawn += 1;
            if ours_box != theirs_box {
                assert!(
                    ours_box
                        .iter()
                        .zip(theirs_box)
                        .all(|(a, b)| (a - b).abs() <= 1),
                    "bitmap box of glyph {glyph} in {path}: {ours_box:?} against {theirs_box:?}"
                );
                moved += 1;
                continue;
            }
            let mut ours = vec![0u8; (bbox.width * bbox.rows) as usize];
            font.render_glyph(glyph, PIXEL_SIZE, &mut ours).unwrap();
            let pitch = bitmap.pitch() as usize;
            for row in 0..bbox.rows as usize {
                for col in 0..bbox.width as usize {
                    let theirs = bitmap.buffer()[row * pitch + col];
                    let mine = ours[row * bbox.width as usize + col];
                    flipped += ((theirs > 127) != (mine > 127)) as usize;
                }
            }
            pixels += ours.len();
        }
        // Makie keeps only whether a pixel is more than half covered. vello_cpu flattens curves to
        // within a quarter pixel, which moves some edge pixels across that line.
        assert!(
            moved * 100 <= drawn,
            "{moved} of {drawn} bitmap boxes differ in {path}"
        );
        let share = flipped as f64 / pixels.max(1) as f64;
        assert!(
            share < 0.003,
            "{flipped} of {pixels} pixels changed side in {path}"
        );
    }
}
