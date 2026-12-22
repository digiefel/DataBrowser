// Scatter plots of many points, drawn in two steps. This file continues sprites.wgsl.
//
//     every point ── cs_nearest, cs_index ──▶ the nearest point of each pixel ── fs_splat ──▶ picture
//
// First, two compute shaders put every point into the pixel of its centre, and keep the nearest point
// of each pixel. Then each pixel of the picture looks at the pixels around it, as far as a marker
// reaches, and lays the nearest markers that cover it over one another. All markers of such a plot have
// the same shape and size, so of two points with the same pixel the nearer one hides the other. The
// second step takes the same time for any number of points. `splat_radius` in splat.rs decides which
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
};

const TILE: u32 = 32u; // the pixels along a side of a tile

@group(1) @binding(0) var<uniform> splat: Splat;
// For each pixel of the grid, how near its nearest point is (0 for none), and the index of that point plus one.
@group(1) @binding(1) var<storage, read_write> nearest_rw: array<atomic<u32>>;
@group(1) @binding(2) var<storage, read_write> index_rw: array<atomic<u32>>;
// For each tile of the grid, whether it has a point.
@group(1) @binding(3) var<storage, read_write> tiles_rw: array<atomic<u32>>;
@group(1) @binding(1) var<storage, read> nearest: array<u32>;
@group(1) @binding(2) var<storage, read> index: array<u32>;
@group(1) @binding(3) var<storage, read> tiles: array<u32>;

fn tile_of(cell: vec2<u32>) -> u32 {
    let tile = cell / TILE;
    return tile.x + tile.y * ((splat.columns + TILE - 1u) / TILE);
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
    tile: u32,
    nearness: u32, // larger for a nearer point, and at least 1; 0 for a point that isn't drawn
};

fn splat_place(src_idx: u32) -> Place {
    if (src_idx >= splat.count || is_hidden(src_idx)) {
        return Place(0u, 0u, 0u);
    }
    let centre = splat_centre(src_idx);
    let at = floor(centre.xy) + f32(splat.radius);
    let grid = splat.size + 2.0 * f32(splat.radius);
    if (!all(at >= vec2<f32>(0.0)) || !all(at < grid) || !(centre.z >= 0.0 && centre.z <= 1.0)) {
        return Place(0u, 0u, 0u);
    }
    let cell = vec2<u32>(at);
    return Place(cell.x + cell.y * splat.columns, tile_of(cell), 2u + u32((1.0 - centre.z) * 16777213.0));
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
        atomicMax(&index_rw[place.at], src_idx + 1u);
        atomicStore(&tiles_rw[place.tile], 1u);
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

// How many markers `covering` lays over one another in a pixel. Where markers are dense, a pixel lies on
// the smooth edges of several, which together hide what is behind them.
const LAYERS: u32 = 4u;

// The markers that cover a pixel, the nearest on top. The depth and index are those of the nearest.
fn covering(position: vec4<f32>) -> Covering {
    let here = position.xy - splat.origin;
    let radius = splat.radius;
    let first_cell = vec2<u32>(max(floor(here), vec2<f32>(0.0))); // the grid begins `radius` before the viewport
    let last_cell = first_cell + 2u * radius;
    let missing = Covering(vec4<f32>(0.0), 1.0, 0u);
    if (tiles[tile_of(first_cell)] == 0u && tiles[tile_of(last_cell)] == 0u
        && tiles[tile_of(vec2<u32>(first_cell.x, last_cell.y))] == 0u && tiles[tile_of(vec2<u32>(last_cell.x, first_cell.y))] == 0u) {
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
    let reach = 0.5 * abs(ms) + (0.8 + max(0.0, u.strokewidth * u.px_per_unit)) / pixels_per_unit;
    let to_uv = vec2<f32>(1.0, -1.0) / ms;

    var marker: VsOut;
    marker.uvscale = pixels_per_unit * min(abs(ms.x), abs(ms.y));
    marker.sdf_uv = u.uniform_sdf_uv;
    marker.distancefield_scale = -1.0 / max((u.uniform_sdf_uv.z - u.uniform_sdf_uv.x) * u.atlas_size, 1e-4);
    marker.strokecolor = u.uniform_strokecolor;
    marker.sprite_scale = ms;
    let uv_dx = to_marker * vec2<f32>(1.0, 0.0) * to_uv;
    let uv_dy = to_marker * vec2<f32>(0.0, -1.0) * to_uv;

    // The nearest markers found so far, the nearest first.
    var layers: array<Covering, LAYERS>;
    var nearnesses: array<u32, LAYERS>;
    for (var y = first_cell.y; y <= last_cell.y; y++) {
        for (var x = first_cell.x; x <= last_cell.x; x++) {
            let at = x + y * splat.columns;
            let nearness = nearest[at];
            if (nearness == 0u || nearness < nearnesses[LAYERS - 1u]) {
                continue;
            }
            let src_idx = index[at] - 1u;
            let centre = splat_centre(src_idx);
            let offset = here - centre.xy;
            let on_marker = to_marker * vec2<f32>(offset.x, -offset.y);
            if (any(abs(on_marker) > reach)) {
                continue;
            }
            marker.uv = vec2<f32>(0.5) + on_marker * to_uv;
            marker.color = point_color(src_idx);
            let color = sprite_color(marker, uv_dx, uv_dy);
            if (color.a <= 0.001) {
                continue;
            }
            // Move the farther markers down by one, and put this one in their place.
            var k = LAYERS;
            while (k > 0u && (nearness > nearnesses[k - 1u] || (nearness == nearnesses[k - 1u] && src_idx > layers[k - 1u].src_idx))) {
                if (k < LAYERS) {
                    layers[k] = layers[k - 1u];
                    nearnesses[k] = nearnesses[k - 1u];
                }
                k--;
            }
            if (k < LAYERS) {
                layers[k] = Covering(color, centre.z, src_idx);
                nearnesses[k] = nearness;
            }
        }
    }
    if (nearnesses[0] == 0u) {
        return missing;
    }
    var mixed = vec3<f32>(0.0);
    var alpha = 0.0;
    for (var k = 0u; k < LAYERS && nearnesses[k] > 0u; k++) {
        let seen = layers[k].color.a * (1.0 - alpha);
        mixed += layers[k].color.rgb * seen;
        alpha += seen;
    }
    return Covering(vec4<f32>(mixed / alpha, alpha), layers[0].depth, layers[0].src_idx);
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
