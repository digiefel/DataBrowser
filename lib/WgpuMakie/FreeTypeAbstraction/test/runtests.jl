using Test, FreeTypeAbstraction
using FreeTypeAbstraction: get_extent, glyph_index, glyph_outline, fill_path, renderface, PathCode,
    MOVE, LINE, QUAD, CUBIC, CLOSE, inkwidth, inkheight, hadvance, leftinkbound, topinkbound
using GeometryBasics: Point2f, Vec2f

# A font of the system: DejaVu Sans on Linux, Helvetica or Arial elsewhere.
const font = something(findfont("dejavu sans"), findfont("helvetica"), findfont("arial"))

@testset "face" begin
    @test font.units_per_EM > 0
    @test font.ascender > 0 > font.descender
    @test font.height >= font.ascender - font.descender
    @test !isempty(font.family_name)
    @test font.num_glyphs > 100
end

@testset "glyph metrics match the outline" begin
    # The ink box is the control box of the outline's points, in font units.
    for ch in "AgQ%"
        codes, points = glyph_outline(font, ch)
        @test first(codes) == MOVE
        lo = floor.(Int, (minimum(first, points), minimum(last, points)))
        hi = ceil.(Int, (maximum(first, points), maximum(last, points)))
        ext = get_extent(font, ch) .* Vec2f(font.units_per_EM)
        @test round(Int, leftinkbound(ext)) == lo[1]
        @test round(Int, topinkbound(ext)) == hi[2]
        @test round(Int, inkwidth(ext)) == hi[1] - lo[1]
        @test round(Int, inkheight(ext)) == hi[2] - lo[2]
        @test hadvance(ext) > 0
    end
    @test glyph_outline(font, ' ') == (PathCode[], Point2f[])
    @test glyph_index(font, '\U10FFFD') == 0
end

@testset "glyph bitmaps cover the ink box" begin
    px = 320
    for ch in "AgQ"
        bitmap, ext = renderface(font, ch, px)
        # Hinting moves edges by less than a pixel, and the box is widened to whole pixels.
        @test abs(size(bitmap, 1) - inkwidth(ext)) <= 2
        @test abs(size(bitmap, 2) - inkheight(ext)) <= 2
        @test maximum(bitmap) == 255
        # Every border row and column touches the ink.
        @test any(>(0), bitmap[1, :]) && any(>(0), bitmap[end, :])
        @test any(>(0), bitmap[:, 1]) && any(>(0), bitmap[:, end])
    end
    bitmap, _ = renderface(font, ' ', 320)
    @test isempty(bitmap)
end

@testset "fill_path" begin
    # A square from (2, 1) to (6, 3) in a 8×4 bitmap, y up: rows 2 and 3 from the top, columns 3 to 6.
    codes = [MOVE, LINE, LINE, LINE, CLOSE]
    points = Point2f[(2, 1), (6, 1), (6, 3), (2, 3)]
    expected = zeros(UInt8, 8, 4)
    expected[3:6, 2:3] .= 255
    @test fill_path(codes, points, 8, 4) == expected
    # Half a pixel of coverage at a vertical edge.
    @test fill_path(codes, Point2f[(2.5, 1), (6, 1), (6, 3), (2.5, 3)], 8, 4)[3, 2] in 127:128
    @test_throws ArgumentError fill_path([MOVE, CUBIC], Point2f[(0, 0), (1, 1)], 4, 4)
end

@testset "fonts are closed once" begin
    f = FTFont(font.mmapped)
    finalize(f)
    finalize(f)
    @test_throws ErrorException glyph_index(f, 'A')
end
