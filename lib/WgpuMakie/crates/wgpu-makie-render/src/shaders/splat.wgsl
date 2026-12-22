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
};

@group(1) @binding(0) var<uniform> splat: Splat;
// For each pixel of the grid, how near its nearest point is (0 for none), and which point it is: the
// lowest bits hold its place in the pixel, first down and then across, and the others its index plus one.
@group(1) @binding(1) var<storage, read_write> nearest_rw: array<atomic<u32>>;
@group(1) @binding(2) var<storage, read_write> index_rw: array<atomic<u32>>;
// Which pixels of the grid have a point: a bit for each, with 32 pixels of a row in one number.
@group(1) @binding(3) var<storage, read_write> filled_rw: array<atomic<u32>>;
@group(1) @binding(1) var<storage, read> nearest: array<u32>;
@group(1) @binding(2) var<storage, read> index: array<u32>;
@group(1) @binding(3) var<storage, read> filled: array<u32>;

// How many numbers of `filled` hold a row of the grid.
fn filled_row() -> u32 {
    return (splat.columns + 31u) / 32u;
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
    }
}

@vertex
fn vs_splat(@builtin(vertex_index) vid: u32) -> @builtin(position) vec4<f32> {
    return vec4<f32>(f32(vid & 1u) * 4.0 - 1.0, f32(vid >> 1u) * 4.0 - 1.0, 0.0, 1.0);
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
const SAMPLES_A = mat4x2<f32>(0.0625, -0.1875, -0.0625, 0.1875, 0.3125, 0.0625, -0.1875, -0.3125);
const SAMPLES_B = mat4x2<f32>(-0.3125, 0.3125, -0.4375, -0.0625, 0.1875, 0.4375, 0.4375, -0.4375);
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

// What a pixel shows of the markers. At each of eight places in the pixel, the nearest marker that covers
// the place is seen there, with its fill or its stroke, and the pixel gets the mean of the eight. So where
// markers meet, the background shows only through real gaps between them. The depth and index are those of
// the nearest marker.
fn covering(position: vec4<f32>) -> Covering {
    let here = position.xy - splat.origin;
    let radius = splat.radius;
    let first_cell = vec2<u32>(max(floor(here), vec2<f32>(0.0))); // the grid begins `radius` before the viewport
    let missing = Covering(vec4<f32>(0.0), 1.0, 0u);

    // The filled pixels around this one: for each row, a bit for each column.
    let width = 2u * radius + 1u;
    let word = first_cell.x / 32u;
    let shift = first_cell.x % 32u;
    let row_length = filled_row();
    var rows: array<u32, 31>;
    var any_filled = 0u;
    for (var y = 0u; y < width; y++) {
        let at = (first_cell.y + y) * row_length + word;
        var bits = filled[at] >> shift;
        if (shift + width > 32u) {
            bits |= filled[at + 1u] << (32u - shift);
        }
        bits &= (2u << (width - 1u)) - 1u;
        rows[y] = bits;
        any_filled |= bits;
    }
    if (any_filled == 0u) {
        return missing;
    }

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
    let step = 1.0 / f32(1u << splat.place_bits);
    let place_mask = (1u << splat.place_bits) - 1u;
    let from_grid = here + f32(radius) - 0.5 * step;
    // From the middle row outwards, because a marker in the middle hides most of the others.
    for (var n = 0u; n < width; n++) {
        let row = select(radius - (n + 1u) / 2u, radius + n / 2u, n % 2u == 0u);
        let y = first_cell.y + row;
        var bits = rows[row];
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
                for (var k = 0u; k < 4u; k++) {
                    let inside_a = inside_shape(uv + uv_from_pixels * SAMPLES_A[k], ms, uvscale) + stroke;
                    let inside_b = inside_shape(uv + uv_from_pixels * SAMPLES_B[k], ms, uvscale) + stroke;
                    covers_a[k] = inside_a > 0.0;
                    covers_b[k] = inside_b > 0.0;
                    on_stroke_a[k] = inside_a < fill_from;
                    on_stroke_b[k] = inside_b < fill_from;
                }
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
    var sum = vec3<f32>(0.0);
    var seen = 0.0;
    var top_idx = 0u;
    var last_entry = 0u;
    var fill = vec3<f32>(0.0);
    for (var k = 0u; k < 8u; k++) {
        let nearness = select(near_b[k & 3u], near_a[k & 3u], k < 4u);
        let entry = select(entry_b[k & 3u], entry_a[k & 3u], k < 4u);
        if (nearness == 0u) {
            continue;
        }
        let src_idx = (entry >> (2u * splat.place_bits)) - 1u;
        if (entry != last_entry) {
            fill = point_color(src_idx).rgb;
            last_entry = entry;
        }
        if (nearness == top) {
            top_idx = src_idx;
        }
        let on_stroke = select(stroke_b[k & 3u], stroke_a[k & 3u], k < 4u);
        sum += select(fill, u.uniform_strokecolor.rgb, on_stroke);
        seen += 1.0;
    }
    return Covering(vec4<f32>(sum / seen, seen / 8.0), 1.0 - f32(top - 2u) / 16777213.0, top_idx);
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
