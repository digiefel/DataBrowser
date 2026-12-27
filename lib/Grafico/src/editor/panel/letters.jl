# Letters drawn when Julia precompiles Grafico. Makie draws a letter from its distance field, an image
# that says how far each pixel lies from the edge of the letter. It takes about 20 ms to compute one, so
# a new panel with 90 different letters would open two seconds later.

# The distance field of each letter in each font, under the number that Makie gives the letter.
function draw_letters(fonts, letters)
    atlas = Makie.TextureAtlas()
    fields = Dict{UInt32, Matrix{Float16}}()
    for name in fonts, letter in letters
        font = Makie.find_font_for_char(letter, Makie.to_font(name))
        # Makie draws the letter with a copy of the font, and looks for that copy here first. If it made one for each letter,
        # Julia's garbage collector could free the copy while Makie still reads the letter from it. The letter then comes out
        # wrong, or Julia crashes.
        get!(() -> Makie.copy_font(font), Makie.ATLAS_FONT_CACHE, font)
        hash, _ = Makie.get_marker_hash(atlas, letter, font)
        fields[hash] = Makie.get_glyph_sdf(atlas, hash)
    end
    return fields
end

foreach(include_dependency, (TEXT_FONT, TITLE_FONT, CODE_FONT))
const DRAWN_LETTERS = draw_letters((TEXT_FONT, TITLE_FONT, CODE_FONT), [' ':'~'; '…'; '×'; 'ƒ'])

# Put these letters in the atlas, the image that holds all the distance fields of Makie. This does what
# `Makie.insert_glyph!` does after it has computed a field.
function insert_drawn_letters!(atlas)
    for (hash, field) in DRAWN_LETTERS
        haskey(atlas.mapping, hash) && continue
        place = push!(atlas.rectangle_packer, Makie.Rect2{Int32}(0, 0, size(field)...))
        place === nothing && return
        atlas.data[place.area] = field
        foreach(f -> f(field, place.area), atlas.font_render_callback)
        low, high = (minimum(place.area) .+ 0.5) ./ size(atlas), (maximum(place.area) .- 0.5) ./ size(atlas)
        push!(atlas.uv_rectangles, Vec4f(low..., high...))
        atlas.mapping[hash] = length(atlas.uv_rectangles)
    end
    return
end
