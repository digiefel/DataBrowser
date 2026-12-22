// Scatter plots of many points, drawn in two steps. This file continues sprites.wgsl.
//
//     every point ── cs_nearest, cs_index ──▶ the nearest point of each pixel ── fs_splat ──▶ picture
//
// First, two compute shaders put every point into the pixel of its centre, and keep the nearest point
// of each pixel. Then each pixel of the picture looks at the pixels around it, as far as a marker
// reaches, and shows the nearest one at each of four places in the pixel. All markers of such a plot have
// the same shape and size, so of two points with the same pixel the nearer one hides the other.
// The grid also holds where in its pixel each nearest point lies, so that a pixel can find the markers
// that cover it without reading the points. It reads only those that it draws. `splat_radius` in splat.rs decides which
// plots are drawn this way.
//
// The grid of pixels is larger than the viewport by `radius` on each side, for markers that reach into it.

struct Splat {
    origin: vec2<f32>, // the top left corner of the viewport, in pixels of the picture
    size: vec2<f32>,   // the size of the viewport in pixels
    count: u32,        // the number of points
    row: u32,          // the number of points in a row of the dispatch
    radius: u32,       // how far a marker reaches from the pixel of its centre
    columns: u32,      // the width of the grid
    place_bits: u32,   // the bits of `entry` that hold the place of a point in its pixel, for each direction
    tiles_at: u32,     // where the tiles begin in `filled`
};

const TILE: u32 = 16u; // the pixels along a side of a tile

@group(1) @binding(0) var<uniform> splat: Splat;
// For each pixel of the grid, its nearest point: how near it is (0 for none), and which point it is. The
// lowest bits of `entry` hold the place of the point in the pixel, first down and then across, and the others
// its index plus one.
struct CellRw {
    nearness: atomic<u32>,
    entry: atomic<u32>,
};
struct Cell {
    nearness: u32,
    entry: u32,
};
@group(1) @binding(1) var<storage, read_write> cells_rw: array<CellRw>;
// Which pixels of the grid have a point: a bit for each, with 32 pixels of a row in one number.
// After them, a number for each tile of the viewport: 1 if a marker may reach into it. Only these tiles are drawn.
@group(1) @binding(2) var<storage, read_write> filled_rw: array<atomic<u32>>;
@group(1) @binding(1) var<storage, read> cells: array<Cell>;
@group(1) @binding(2) var<storage, read> filled: array<u32>;

// How many numbers of `filled` hold a row of the grid.
fn filled_row() -> u32 {
    return (splat.columns + 31u) / 32u;
}

// How many tiles lie side by side in the viewport.
fn tile_columns() -> u32 {
    return (splat.columns - 2u * splat.radius + TILE - 1u) / TILE;
}

// The centre of the marker of a point, in pixels from the top left corner of the viewport, and its depth.
fn splat_centre(src_idx: u32) -> vec3<f32> {
    let clip = sprite_centre(positions[src_idx].xyz, u.uniform_quad_scale, u.uniform_quad_offset, u.uniform_marker_offset.xyz, u.uniform_rotation);
    let ndc = clip.xyz / clip.w;
    return vec3<f32>((ndc.xy * vec2<f32>(0.5, -0.5) + vec2<f32>(0.5)) * splat.size, ndc.z * 0.5 + 0.5 + u.depth_shift);
}

// Whether a point draws nothing: its position or colour is missing, or a clip plane cuts it off.
fn is_hidden(src_idx: u32) -> bool {
    let p = positions[src_idx].xyz;
    if (!all(p == p) || any(abs(p) > vec3<f32>(1e30))) {
        return true;
    }
    if (u.color_mode == 2u) {
        let value = scalar_colors[src_idx];
        if (value < u.colorrange.x) { return u.lowclip_color.a <= 0.0; }
        if (value > u.colorrange.y) { return u.highclip_color.a <= 0.0; }
        if (value != value) { return u.nan_color.a <= 0.0; }
    }
    let world = (u.model * vec4<f32>(p, 1.0)).xyz;
    for (var k = 0u; k < u.num_clip_planes; k++) {
        if (dot(world, u.clip_planes[k].xyz) < u.clip_planes[k].w) { return true; }
    }
    return false;
}

struct Place {
    at: u32,       // the pixel of the grid
    cell: vec2<u32>, // its column and row
    within: u32,   // where in the pixel the point lies, as the lowest bits of `entry` hold it
    nearness: u32, // larger for a nearer point, and at least 1; 0 for a point that isn't drawn
};

fn splat_place(src_idx: u32) -> Place {
    if (src_idx >= splat.count || is_hidden(src_idx)) {
        return Place(0u, vec2<u32>(0u), 0u, 0u);
    }
    let centre = splat_centre(src_idx);
    let at = floor(centre.xy) + f32(splat.radius);
    let grid = splat.size + 2.0 * f32(splat.radius);
    if (!all(at >= vec2<f32>(0.0)) || !all(at < grid) || !(centre.z >= 0.0 && centre.z <= 1.0)) {
        return Place(0u, vec2<u32>(0u), 0u, 0u);
    }
    let cell = vec2<u32>(at);
    let within = vec2<u32>(fract(centre.xy) * f32(1u << splat.place_bits));
    return Place(cell.x + cell.y * splat.columns, cell, (within.x << splat.place_bits) | within.y, 2u + u32((1.0 - centre.z) * 16777213.0));
}

@compute @workgroup_size(256)
fn cs_nearest(@builtin(global_invocation_id) id: vec3<u32>) {
    let place = splat_place(id.x + id.y * splat.row);
    if (place.nearness > 0u) {
        atomicMax(&cells_rw[place.at].nearness, place.nearness);
    }
}

@compute @workgroup_size(256)
fn cs_index(@builtin(global_invocation_id) id: vec3<u32>) {
    let src_idx = id.x + id.y * splat.row;
    let place = splat_place(src_idx);
    // Two shaders may round the same depth differently, by one step. Of points with the same depth, the
    // last one is on top, as when the markers are drawn one after the other.
    if (place.nearness > 0u && place.nearness + 1u >= atomicLoad(&cells_rw[place.at].nearness)) {
        atomicMax(&cells_rw[place.at].entry, ((src_idx + 1u) << (2u * splat.place_bits)) | place.within);
        atomicOr(&filled_rw[place.cell.y * filled_row() + place.cell.x / 32u], 1u << (place.cell.x % 32u));
        // The grid begins `radius` before the viewport, so the marker reaches from `cell - 2 radius` to `cell`.
        let reach = vec2<u32>(2u * splat.radius);
        let first = (max(place.cell, reach) - reach) / TILE;
        let last = min(place.cell, vec2<u32>(ceil(splat.size)) - 1u) / TILE;
        for (var y = first.y; y <= last.y; y++) {
            for (var x = first.x; x <= last.x; x++) {
                atomicStore(&filled_rw[splat.tiles_at + x + y * tile_columns()], 1u);
            }
        }
    }
}

// One square for each tile. The square of a tile without markers has no area.
@vertex
fn vs_splat(@builtin(vertex_index) vid: u32, @builtin(instance_index) tile: u32) -> @builtin(position) vec4<f32> {
    if (filled[splat.tiles_at + tile] == 0u) {
        return vec4<f32>(2.0, 2.0, 0.0, 1.0);
    }
    let corner = vec2<u32>(tile % tile_columns(), tile / tile_columns()) + vec2<u32>(vid & 1u, vid >> 1u);
    let ndc = vec2<f32>(corner * TILE) / splat.size * vec2<f32>(2.0, -2.0) + vec2<f32>(-1.0, 1.0);
    return vec4<f32>(ndc, 0.0, 1.0);
}

struct Covering {
    color: vec4<f32>,
    depth: f32,
    src_idx: u32,
};

// Where in its pixel a point lies, from its entry in the grid.
fn place_in_pixel(entry: u32, step: f32, mask: u32) -> vec2<f32> {
    return vec2<f32>(f32((entry >> splat.place_bits) & mask), f32(entry & mask)) * step;
}

// Whether the marker of `a` is in front of the one of `b`. Of markers with the same depth, the last one is on top.
fn in_front(a: Cell, b: Cell) -> bool {
    return a.nearness > b.nearness || (a.nearness == b.nearness && a.entry > b.entry);
}

fn depth_of(cell: Cell) -> f32 {
    return 1.0 - f32(cell.nearness - 2u) / 16777213.0;
}

fn point_of(cell: Cell) -> u32 {
    return (cell.entry >> (2u * splat.place_bits)) - 1u;
}

// Which of `width` pixels in a row of the grid have a point: a bit for each. They begin at bit `shift` of `filled[at]`.
fn filled_around(at: u32, shift: u32, width: u32) -> u32 {
    var bits = filled[at] >> shift;
    if (shift + width > 32u) {
        bits |= filled[at + 1u] << (32u - shift);
    }
    return bits & ((2u << (width - 1u)) - 1u);
}

// The colour that a marker shows at one place in the pixel, and 1; or zeros if there is no marker.
fn shown(entry: u32, on_stroke: bool) -> vec4<f32> {
    if (entry == 0u) {
        return vec4<f32>(0.0);
    }
    if (on_stroke) {
        return vec4<f32>(u.uniform_strokecolor.rgb, 1.0);
    }
    return vec4<f32>(point_color((entry >> (2u * splat.place_bits)) - 1u).rgb, 1.0);
}

// What a pixel shows of the markers. At each of four places in the pixel, the nearest marker that covers the
// place is seen there, with its fill or its stroke, and the pixel gets the mean of the four, as `fs_opaque`
// does. The depth and index are those of the nearest marker.
//
// Most markers around a pixel are hidden by one that covers all of the pixel. So a first pass finds the
// nearest such marker, and only the markers in front of it are then tested at the four places.
fn covering(position: vec4<f32>) -> Covering {
    let here = position.xy - splat.origin;
    let radius = splat.radius;
    let width = 2u * radius + 1u;
    let first_cell = vec2<u32>(max(floor(here), vec2<f32>(0.0))); // the grid begins `radius` before the viewport
    let missing = Covering(vec4<f32>(0.0), 1.0, 0u);

    // From the pixels of the screen to the marker, which is the same for every point: these markers face
    // the screen and have the same size at any distance.
    let trans = marker_transform(u.uniform_rotation);
    let half_size = 0.5 * splat.size;
    let across = trans[0].xy * half_size;
    let up = trans[1].xy * half_size;
    let area = across.x * up.y - across.y * up.x;
    let to_marker = mat2x2<f32>(vec2<f32>(up.y, -across.y) / area, vec2<f32>(-up.x, across.x) / area);
    let ms = u.f32c_scale.xy * u.uniform_quad_scale;
    let pixels_per_unit = sqrt(abs(area));
    let to_uv = vec2<f32>(1.0, -1.0) / ms;
    let uv_from_pixels = mat2x2<f32>(to_marker[0] * to_uv, -to_marker[1] * to_uv);
    let uvscale = pixels_per_unit * min(abs(ms.x), abs(ms.y));
    let stroke = max(0.0, u.strokewidth * u.px_per_unit);
    let sdf_uv = u.uniform_sdf_uv;
    let rim = select(SAMPLES_REACH, 1.5, u.sdf_shape == 3u); // distances from the atlas are less exact
    // The stroke lies outside the shape, or inside it if its width is negative.
    let fill_from = stroke + max(0.0, -u.strokewidth * u.px_per_unit);

    let word = first_cell.x / 32u;
    let shift = first_cell.x % 32u;
    let row_length = filled_row();
    let step = 1.0 / f32(1u << splat.place_bits);
    let place_mask = (1u << splat.place_bits) - 1u;
    let from_grid = here + f32(radius) - 0.5 * step;

    var whole = Cell(1u, 0u);  // the nearest marker that covers the whole pixel
    var front = Cell(0u, 0u);  // the nearest marker that reaches the pixel
    var whole_is_fill = false; // whether the stroke of `whole` stays outside the pixel
    // From the middle row outwards, because a marker in the middle hides most of the others.
    for (var n = 0u; n < width; n++) {
        let y = first_cell.y + select(radius - (n + 1u) / 2u, radius + n / 2u, n % 2u == 0u);
        var bits = filled_around(y * row_length + word, shift, width);
        while (bits != 0u) {
            let x = first_cell.x + firstTrailingBit(bits);
            bits &= bits - 1u;
            let cell = cells[x + y * splat.columns];
            if (cell.nearness < whole.nearness) {
                continue;
            }
            let uv = vec2<f32>(0.5) + uv_from_pixels * (from_grid - vec2<f32>(f32(x), f32(y)) - place_in_pixel(cell.entry, step, place_mask));
            let inside = inside_shape(uv, ms, uvscale, sdf_uv) + stroke;
            if (inside > -rim && in_front(cell, front)) {
                front = cell;
            }
            if (inside >= rim && in_front(cell, whole)) {
                whole = cell;
                whole_is_fill = inside >= fill_from + rim;
            }
        }
    }
    if (front.nearness == 0u) {
        return missing;
    }
    if (front.entry == whole.entry && whole_is_fill) {
        return Covering(shown(whole.entry, false), depth_of(whole), point_of(whole));
    }

    // For each of the four places, its nearest marker, and whether the place lies on the stroke of that marker.
    var nearness = vec4<u32>(0u);
    var entry = vec4<u32>(0u);
    var on_stroke = vec4<bool>(false);
    for (var y = first_cell.y; y < first_cell.y + width; y++) {
        var bits = filled_around(y * row_length + word, shift, width);
        while (bits != 0u) {
            let x = first_cell.x + firstTrailingBit(bits);
            bits &= bits - 1u;
            let cell = cells[x + y * splat.columns];
            if (cell.nearness < whole.nearness) {
                continue;
            }
            let uv = vec2<f32>(0.5) + uv_from_pixels * (from_grid - vec2<f32>(f32(x), f32(y)) - place_in_pixel(cell.entry, step, place_mask));
            let inside = inside_shape_4(uv, uv_from_pixels[0], uv_from_pixels[1], ms, uvscale, sdf_uv) + stroke;
            let n = vec4<u32>(cell.nearness);
            let e = vec4<u32>(cell.entry);
            let seen = (inside > vec4<f32>(0.0)) & ((n > nearness) | ((n == nearness) & (e > entry)));
            nearness = select(nearness, n, seen);
            entry = select(entry, e, seen);
            on_stroke = select(on_stroke, inside < vec4<f32>(fill_from), seen);
        }
    }
    let sum = shown(entry.x, on_stroke.x) + shown(entry.y, on_stroke.y) + shown(entry.z, on_stroke.z) + shown(entry.w, on_stroke.w);
    if (sum.a == 0.0) {
        return missing;
    }
    // The nearest marker of the four places. `front` may reach only the space between them.
    var top = Cell(nearness.x, entry.x);
    if (in_front(Cell(nearness.y, entry.y), top)) { top = Cell(nearness.y, entry.y); }
    if (in_front(Cell(nearness.z, entry.z), top)) { top = Cell(nearness.z, entry.z); }
    if (in_front(Cell(nearness.w, entry.w), top)) { top = Cell(nearness.w, entry.w); }
    return Covering(vec4<f32>(sum.rgb / sum.a, sum.a / 4.0), depth_of(top), point_of(top));
}

struct SplatOut {
    @location(0) color: vec4<f32>,
    @builtin(frag_depth) depth: f32,
};

@fragment
fn fs_splat(@builtin(position) position: vec4<f32>) -> SplatOut {
    let found = covering(position);
    if (found.color.a <= 0.001) {
        discard;
    }
    return SplatOut(found.color, found.depth);
}

struct SplatPick {
    @location(0) id: vec2<u32>,
    @builtin(frag_depth) depth: f32,
};

@fragment
fn fs_splat_pick(@builtin(position) position: vec4<f32>) -> SplatPick {
    let found = covering(position);
    if (found.color.a <= 0.1) {
        discard;
    }
    return SplatPick(vec2<u32>(u.object_id, found.src_idx), found.depth);
}
