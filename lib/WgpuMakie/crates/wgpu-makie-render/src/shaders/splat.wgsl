// Scatter plots of many points, drawn in two steps. This file continues sprites.wgsl.
//
//     every point ── cs_nearest, cs_index ──▶ the nearest point of each pixel ── fs_splat ──▶ picture
//
// First, two compute shaders put every point into the pixel of its centre, and keep the nearest point
// of each pixel. Then each pixel of the picture looks at the pixels around it, as far as a marker
// reaches, and shows the nearest one at each of eight places in the pixel. All markers of such a plot have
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
    place_bits: u32,   // the bits of `index` that hold the place of a point in its pixel, for each direction
    tiles_at: u32,     // where the tiles begin in `filled`
};

const TILE: u32 = 8u; // the pixels along a side of a tile

@group(1) @binding(0) var<uniform> splat: Splat;
// For each pixel of the grid, how near its nearest point is (0 for none), and which point it is: the
// lowest bits hold its place in the pixel, first down and then across, and the others its index plus one.
@group(1) @binding(1) var<storage, read_write> nearest_rw: array<atomic<u32>>;
@group(1) @binding(2) var<storage, read_write> index_rw: array<atomic<u32>>;
// Which pixels of the grid have a point: a bit for each, with 32 pixels of a row in one number.
// After them, a number for each tile of the viewport: 1 if a marker may reach into it. Only these tiles are drawn.
@group(1) @binding(3) var<storage, read_write> filled_rw: array<atomic<u32>>;
@group(1) @binding(1) var<storage, read> nearest: array<u32>;
@group(1) @binding(2) var<storage, read> index: array<u32>;
@group(1) @binding(3) var<storage, read> filled: array<u32>;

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
    within: u32,   // where in the pixel the point lies, as the lowest bits of `index` hold it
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
        atomicMax(&nearest_rw[place.at], place.nearness);
    }
}

@compute @workgroup_size(256)
fn cs_index(@builtin(global_invocation_id) id: vec3<u32>) {
    let src_idx = id.x + id.y * splat.row;
    let place = splat_place(src_idx);
    // Two shaders may round the same depth differently, by one step. Of points with the same depth, the
    // last one is on top, as when the markers are drawn one after the other.
    if (place.nearness > 0u && place.nearness + 1u >= atomicLoad(&nearest_rw[place.at])) {
        atomicMax(&index_rw[place.at], ((src_idx + 1u) << (2u * splat.place_bits)) | place.within);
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

// Where in its pixel a point lies, from its entry in `index`.
fn place_in_pixel(entry: u32, step: f32, mask: u32) -> vec2<f32> {
    return vec2<f32>(f32((entry >> splat.place_bits) & mask), f32(entry & mask)) * step;
}

// Eight places in a pixel, in pixels from its centre, with no two in the same row or column.
const SAMPLES_AX = vec4<f32>(0.0625, -0.0625, 0.3125, -0.1875);
const SAMPLES_AY = vec4<f32>(-0.1875, 0.1875, 0.0625, -0.3125);
const SAMPLES_BX = vec4<f32>(-0.3125, -0.4375, 0.1875, 0.4375);
const SAMPLES_BY = vec4<f32>(0.3125, -0.0625, 0.4375, -0.4375);
const SAMPLES_REACH: f32 = 0.62; // the distance of the farthest place from the centre of the pixel

// How far `uv` lies inside the shape of the markers, in pixels, and negative outside. The stroke isn't part of the shape.
fn inside_shape(uv: vec2<f32>, ms: vec2<f32>, uvscale: f32) -> f32 {
    if (u.sdf_shape == 3u) {
        let atlas = u.uniform_sdf_uv;
        let in_marker = clamp(uv, vec2<f32>(0.0), vec2<f32>(1.0));
        let distance = -sample_sdf(mix(atlas.xy, atlas.zw, in_marker)) / max((atlas.z - atlas.x) * u.atlas_size, 1e-4);
        return (distance - length(uv - in_marker)) * uvscale;
    }
    return shape_distance(uv, ms) * uvscale;
}

// `inside_shape` at four places.
fn inside_shape_4(x: vec4<f32>, y: vec4<f32>, ms: vec2<f32>, uvscale: f32) -> vec4<f32> {
    if (u.sdf_shape == 0u) {
        let dx = x - 0.5;
        let dy = y - 0.5;
        return (0.5 - sqrt(dx * dx + dy * dy)) * uvscale;
    }
    return vec4<f32>(
        inside_shape(vec2<f32>(x.x, y.x), ms, uvscale),
        inside_shape(vec2<f32>(x.y, y.y), ms, uvscale),
        inside_shape(vec2<f32>(x.z, y.z), ms, uvscale),
        inside_shape(vec2<f32>(x.w, y.w), ms, uvscale),
    );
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

// What a pixel shows of the markers. At each of eight places in the pixel, the nearest marker that covers
// the place is seen there, with its fill or its stroke, and the pixel gets the mean of the eight. So where
// markers meet, the background shows only through real gaps between them. The depth and index are those of
// the nearest marker.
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
    let rim = select(SAMPLES_REACH, 1.5, u.sdf_shape == 3u); // distances from the atlas are less exact

    // For each of the eight places, how near its nearest marker is, and the entry of that marker in `index`.
    var near_a = vec4<u32>(0u);
    var near_b = vec4<u32>(0u);
    var entry_a = vec4<u32>(0u);
    var entry_b = vec4<u32>(0u);
    // Whether the place lies on the stroke of that marker. The stroke lies outside the shape, or inside it
    // if its width is negative.
    var stroke_a = vec4<bool>(false);
    var stroke_b = vec4<bool>(false);
    let fill_from = stroke + max(0.0, -u.strokewidth * u.px_per_unit);
    var farthest = 1u; // the farthest marker that can still be seen
    let word = first_cell.x / 32u;
    let shift = first_cell.x % 32u;
    let row_length = filled_row();
    let step = 1.0 / f32(1u << splat.place_bits);
    let place_mask = (1u << splat.place_bits) - 1u;
    let from_grid = here + f32(radius) - 0.5 * step;
    // The eight places, from the pixel to the marker.
    let ax = uv_from_pixels[0].x * SAMPLES_AX + uv_from_pixels[1].x * SAMPLES_AY;
    let ay = uv_from_pixels[0].y * SAMPLES_AX + uv_from_pixels[1].y * SAMPLES_AY;
    let bx = uv_from_pixels[0].x * SAMPLES_BX + uv_from_pixels[1].x * SAMPLES_BY;
    let by = uv_from_pixels[0].y * SAMPLES_BX + uv_from_pixels[1].y * SAMPLES_BY;
    // From the middle row outwards, because a marker in the middle hides most of the others.
    for (var n = 0u; n < width; n++) {
        let row = select(radius - (n + 1u) / 2u, radius + n / 2u, n % 2u == 0u);
        let y = first_cell.y + row;
        // The filled pixels of this row: a bit for each column.
        var bits = filled[y * row_length + word] >> shift;
        if (shift + width > 32u) {
            bits |= filled[y * row_length + word + 1u] << (32u - shift);
        }
        bits &= (2u << (width - 1u)) - 1u;
        while (bits != 0u) {
            let x = first_cell.x + firstTrailingBit(bits);
            bits &= bits - 1u;
            let at = x + y * splat.columns;
            let nearness = nearest[at];
            if (nearness < farthest) {
                continue;
            }
            let entry = index[at];
            let uv = vec2<f32>(0.5) + uv_from_pixels * (from_grid - vec2<f32>(f32(x), f32(y)) - place_in_pixel(entry, step, place_mask));
            let inside = inside_shape(uv, ms, uvscale) + stroke;
            if (inside <= -rim) {
                continue;
            }
            var covers_a = vec4<bool>(true);
            var covers_b = vec4<bool>(true);
            var on_stroke_a = vec4<bool>(false);
            var on_stroke_b = vec4<bool>(false);
            if (inside < fill_from + rim) {
                let inside_a = inside_shape_4(uv.x + ax, uv.y + ay, ms, uvscale) + stroke;
                let inside_b = inside_shape_4(uv.x + bx, uv.y + by, ms, uvscale) + stroke;
                covers_a = inside_a > vec4<f32>(0.0);
                covers_b = inside_b > vec4<f32>(0.0);
                on_stroke_a = inside_a < vec4<f32>(fill_from);
                on_stroke_b = inside_b < vec4<f32>(fill_from);
            }
            // Of markers with the same depth, the last one is on top.
            let n = vec4<u32>(nearness);
            let e = vec4<u32>(entry);
            covers_a = covers_a & ((n > near_a) | ((n == near_a) & (e > entry_a)));
            covers_b = covers_b & ((n > near_b) | ((n == near_b) & (e > entry_b)));
            near_a = select(near_a, n, covers_a);
            near_b = select(near_b, n, covers_b);
            entry_a = select(entry_a, e, covers_a);
            entry_b = select(entry_b, e, covers_b);
            stroke_a = select(stroke_a, on_stroke_a, covers_a);
            stroke_b = select(stroke_b, on_stroke_b, covers_b);
            let least = min(near_a, near_b);
            farthest = max(1u, min(min(least.x, least.y), min(least.z, least.w)));
        }
    }

    let most = max(near_a, near_b);
    let top = max(max(most.x, most.y), max(most.z, most.w));
    if (top == 0u) {
        return missing;
    }
    let depth = 1.0 - f32(top - 2u) / 16777213.0;
    // Most pixels of a dense plot show the fill of a single marker.
    let one = entry_a.x;
    if (one != 0u && all(entry_a == vec4<u32>(one)) && all(entry_b == vec4<u32>(one)) && !any(stroke_a) && !any(stroke_b)) {
        return Covering(shown(one, false), depth, (one >> (2u * splat.place_bits)) - 1u);
    }
    let sum = shown(entry_a.x, stroke_a.x) + shown(entry_a.y, stroke_a.y) + shown(entry_a.z, stroke_a.z) + shown(entry_a.w, stroke_a.w)
        + shown(entry_b.x, stroke_b.x) + shown(entry_b.y, stroke_b.y) + shown(entry_b.z, stroke_b.z) + shown(entry_b.w, stroke_b.w);
    let on_top = max(select(vec4<u32>(0u), entry_a, near_a == vec4<u32>(top)), select(vec4<u32>(0u), entry_b, near_b == vec4<u32>(top)));
    let top_entry = max(max(on_top.x, on_top.y), max(on_top.z, on_top.w));
    return Covering(vec4<f32>(sum.rgb / sum.a, sum.a / 8.0), depth, (top_entry >> (2u * splat.place_bits)) - 1u);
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
