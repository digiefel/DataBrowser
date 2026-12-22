// Instanced SDF sprite shader for Makie Scatter and Text primitives.

struct Uniforms {
    proj_view: mat4x4<f32>,
    preprojection: mat4x4<f32>,
    model: mat4x4<f32>,
    uniform_color: vec4<f32>,
    uniform_strokecolor: vec4<f32>,
    glowcolor: vec4<f32>,
    lowclip_color: vec4<f32>,
    highclip_color: vec4<f32>,
    nan_color: vec4<f32>,
    clip_planes: array<vec4<f32>, 8>,
    f32c_scale: vec3<f32>,
    atlas_size: f32,
    resolution: vec2<f32>,
    colorrange: vec2<f32>,
    uniform_quad_scale: vec2<f32>,
    uniform_quad_offset: vec2<f32>,
    uniform_marker_offset: vec4<f32>,
    uniform_rotation: vec4<f32>,
    uniform_sdf_uv: vec4<f32>,
    px_per_unit: f32,
    depth_shift: f32,
    strokewidth: f32,
    glowwidth: f32,
    sdf_shape: u32,
    billboard: u32,
    transform_marker: u32,
    color_mode: u32,        // 0=uniform, 1=per-instance RGBA, 2=per-instance scalar+cmap
    stroke_color_mode: u32, // 0=uniform, 1=per-instance RGBA
    has_quad_scale_buf: u32,
    has_quad_offset_buf: u32,
    has_marker_offset_buf: u32,
    has_rotation_buf: u32,
    has_sdf_uv_buf: u32,
    num_clip_planes: u32,
    object_id: u32,
};

struct SpriteAttrs {
    quad_scale_offset: vec4<f32>, // xy = quad_scale, zw = quad_offset
    marker_offset: vec4<f32>,
    rotation: vec4<f32>,
    sdf_uv: vec4<f32>,
    strokecolor: vec4<f32>,
};

@group(0) @binding(0) var<uniform> u: Uniforms;
@group(0) @binding(1) var<storage, read> positions: array<vec4<f32>>;
@group(0) @binding(2) var<storage, read> colors: array<vec4<f32>>;
@group(0) @binding(3) var<storage, read> scalar_colors: array<f32>;
@group(0) @binding(4) var<storage, read> attrs: array<SpriteAttrs>;
@group(0) @binding(5) var<storage, read> orig_indices: array<u32>;
@group(0) @binding(6) var atlas_tex: texture_2d<f32>;
@group(0) @binding(7) var atlas_samp: sampler;
@group(0) @binding(8) var cmap_tex: texture_2d<f32>;
@group(0) @binding(9) var cmap_samp: sampler;

struct VsOut {
    @builtin(position) clip_pos: vec4<f32>,
    @location(0) uv: vec2<f32>,
    @location(1) uvscale: f32,
    @location(2) distancefield_scale: f32,
    @location(3) sdf_uv: vec4<f32>,
    @location(4) color: vec4<f32>,
    @location(5) strokecolor: vec4<f32>,
    @location(6) sprite_scale: vec2<f32>,
    @location(7) @interpolate(flat) instance_id: u32,
    @location(8) clip_d0: vec4<f32>,
    @location(9) clip_d1: vec4<f32>,
};

fn qmat(q: vec4<f32>) -> mat4x4<f32> {
    let x2 = q.x * 2.0; let y2 = q.y * 2.0; let z2 = q.z * 2.0;
    let xx = q.x * x2; let yy = q.y * y2; let zz = q.z * z2;
    let xy = q.x * y2; let xz = q.x * z2; let yz = q.y * z2;
    let wx = q.w * x2; let wy = q.w * y2; let wz = q.w * z2;
    return mat4x4<f32>(
        vec4<f32>(1.0 - (yy + zz), xy + wz, xz - wy, 0.0),
        vec4<f32>(xy - wz, 1.0 - (xx + zz), yz + wx, 0.0),
        vec4<f32>(xz + wy, yz - wx, 1.0 - (xx + yy), 0.0),
        vec4<f32>(0.0, 0.0, 0.0, 1.0),
    );
}

fn det2(m: mat2x2<f32>) -> f32 {
    return m[0][0] * m[1][1] - m[0][1] * m[1][0];
}

fn eval_cmap(val: f32) -> vec4<f32> {
    let cmin = u.colorrange.x;
    let cmax = u.colorrange.y;
    if (val < cmin) {
        return u.lowclip_color;
    } else if (val > cmax) {
        return u.highclip_color;
    } else if (!(val >= cmin && val <= cmax)) {
        return u.nan_color;
    }
    let span = max(cmax - cmin, 1e-20);
    var i01 = clamp((val - cmin) / span, 0.0, 1.0);
    let tex_w = f32(textureDimensions(cmap_tex, 0).x);
    let step = 1.0 / max(tex_w, 1.0);
    i01 = (1.0 - step) * i01 + 0.5 * step;
    return textureSampleLevel(cmap_tex, cmap_samp, vec2<f32>(i01, 0.5), 0.0);
}

// The square that a point is drawn in, at one of its corners.
struct Corner {
    clip_pos: vec4<f32>,
    pos_world: vec4<f32>,
    uv: vec2<f32>,
    uvscale: f32,
    sprite_scale: vec2<f32>,
    visible: bool,
};

// From the directions of a marker to clip space.
fn marker_transform(rot: vec4<f32>) -> mat4x4<f32> {
    if (u.transform_marker != 0u) {
        return u.proj_view * qmat(rot) * u.model;
    }
    return u.proj_view * qmat(rot);
}

// The centre of the marker of the point `p`, in clip space.
fn sprite_centre(p: vec3<f32>, qs: vec2<f32>, qo: vec2<f32>, mo: vec3<f32>, rot: vec4<f32>) -> vec4<f32> {
    var marker_offset = u.f32c_scale * mo;
    if (u.transform_marker != 0u) {
        marker_offset = mat3x3<f32>(u.model[0].xyz, u.model[1].xyz, u.model[2].xyz) * marker_offset;
    }
    let pre = u.preprojection * (u.model * vec4<f32>(p, 1.0));
    let bbox_centre = u.f32c_scale.xy * (qo + 0.5 * qs);
    return u.proj_view * vec4<f32>(pre.xyz / pre.w + marker_offset, 1.0) + marker_transform(rot) * vec4<f32>(bbox_centre, 0.0, 0.0);
}

fn sprite_corner(vid: u32, src_idx: u32, qs: vec2<f32>, qo: vec2<f32>, mo: vec3<f32>, rot: vec4<f32>) -> Corner {
    var out: Corner;
    out.clip_pos = vec4<f32>(2.0, 2.0, 2.0, 1.0);
    let p_raw = positions[src_idx].xyz;
    if (!all(p_raw == p_raw) || abs(p_raw.x) > 1e30 || abs(p_raw.y) > 1e30 || abs(p_raw.z) > 1e30) {
        return out;
    }

    // The corners of a triangle strip: top left, bottom left, top right, bottom right.
    let side = vec2<f32>(f32(vid >> 1u), f32(1u - (vid & 1u)));
    let local_pos = side - vec2<f32>(0.5);
    let base_uv = vec2<f32>(side.x, 1.0 - side.y);

    let ms = u.f32c_scale.xy * qs;
    let bbox_radius = 0.5 * ms;
    if (abs(bbox_radius.x) < 1e-9 || abs(bbox_radius.y) < 1e-9) {
        return out;
    }

    let trans = marker_transform(rot);
    let vclip = sprite_centre(p_raw, qs, qo, mo, rot);

    let d_ndc_d_clip = mat4x4<f32>(
        vec4<f32>(1.0 / vclip.w, 0.0, 0.0, 0.0),
        vec4<f32>(0.0, 1.0 / vclip.w, 0.0, 0.0),
        vec4<f32>(0.0, 0.0, 1.0 / vclip.w, 0.0),
        vec4<f32>(-vclip.xyz / (vclip.w * vclip.w), 0.0),
    );
    let d_mat = d_ndc_d_clip * trans;
    let scale_xy = 0.5 * u.px_per_unit * u.resolution;
    let dxyv_dxys = mat2x2<f32>(
        vec2<f32>(scale_xy.x * d_mat[0].x, scale_xy.y * d_mat[0].y),
        vec2<f32>(scale_xy.x * d_mat[1].x, scale_xy.y * d_mat[1].y),
    );
    let viewport_from_sprite_scale = max(sqrt(abs(det2(dxyv_dxys))), 1e-6);

    let ppu = u.px_per_unit;
    let bbox_buf = (0.8 + max(0.0, u.strokewidth * ppu) + max(0.0, u.glowwidth * ppu)) / viewport_from_sprite_scale;
    let padded_bbox_size = bbox_radius + sign(bbox_radius) * bbox_buf;

    let quad_vertex = trans * vec4<f32>(2.0 * padded_bbox_size * local_pos, 0.0, 0.0);
    var final_clip = vclip + quad_vertex;
    final_clip.z = final_clip.z * 0.5 + final_clip.w * 0.5 + final_clip.w * u.depth_shift;

    out.clip_pos = final_clip;
    out.pos_world = u.model * vec4<f32>(p_raw, 1.0);
    out.uv = vec2<f32>(0.5) + (base_uv - vec2<f32>(0.5)) * (padded_bbox_size / bbox_radius);
    out.uvscale = viewport_from_sprite_scale * min(abs(ms.x), abs(ms.y));
    out.sprite_scale = ms;
    out.visible = true;
    return out;
}

fn point_color(src_idx: u32) -> vec4<f32> {
    if (u.color_mode == 1u) {
        return colors[src_idx];
    } else if (u.color_mode == 2u) {
        return eval_cmap(scalar_colors[src_idx]);
    }
    return u.uniform_color;
}

@vertex
fn vs_main(@builtin(vertex_index) vid: u32, @builtin(instance_index) iid: u32) -> VsOut {
    var out: VsOut;
    let src_idx = orig_indices[iid];
    // `attrs` holds one record for each point, or a single one when no point has its own.
    let inst_attr = attrs[min(src_idx, arrayLength(&attrs) - 1u)];
    let qs = select(u.uniform_quad_scale, inst_attr.quad_scale_offset.xy, u.has_quad_scale_buf != 0u);
    let qo = select(u.uniform_quad_offset, inst_attr.quad_scale_offset.zw, u.has_quad_offset_buf != 0u);
    let mo = select(u.uniform_marker_offset.xyz, inst_attr.marker_offset.xyz, u.has_marker_offset_buf != 0u);
    let rot = select(u.uniform_rotation, inst_attr.rotation, u.has_rotation_buf != 0u);
    let suv = select(u.uniform_sdf_uv, inst_attr.sdf_uv, u.has_sdf_uv_buf != 0u);

    let corner = sprite_corner(vid, src_idx, qs, qo, mo, rot);
    out.clip_pos = corner.clip_pos;
    if (!corner.visible) {
        return out;
    }
    out.uvscale = corner.uvscale;
    let pixsize_x = max((suv.z - suv.x) * u.atlas_size, 1e-4);
    out.distancefield_scale = -1.0 / pixsize_x;
    out.color = point_color(src_idx);
    out.strokecolor = select(u.uniform_strokecolor, inst_attr.strokecolor, u.stroke_color_mode != 0u);
    out.sdf_uv = suv;
    out.uv = corner.uv;
    out.sprite_scale = corner.sprite_scale;
    out.instance_id = src_idx;

    let pos_world = corner.pos_world;
    var cd0 = vec4<f32>(1.0);
    var cd1 = vec4<f32>(1.0);
    if (u.num_clip_planes > 0u) { cd0.x = dot(pos_world.xyz, u.clip_planes[0].xyz) - u.clip_planes[0].w; }
    if (u.num_clip_planes > 1u) { cd0.y = dot(pos_world.xyz, u.clip_planes[1].xyz) - u.clip_planes[1].w; }
    if (u.num_clip_planes > 2u) { cd0.z = dot(pos_world.xyz, u.clip_planes[2].xyz) - u.clip_planes[2].w; }
    if (u.num_clip_planes > 3u) { cd0.w = dot(pos_world.xyz, u.clip_planes[3].xyz) - u.clip_planes[3].w; }
    if (u.num_clip_planes > 4u) { cd1.x = dot(pos_world.xyz, u.clip_planes[4].xyz) - u.clip_planes[4].w; }
    if (u.num_clip_planes > 5u) { cd1.y = dot(pos_world.xyz, u.clip_planes[5].xyz) - u.clip_planes[5].w; }
    if (u.num_clip_planes > 6u) { cd1.z = dot(pos_world.xyz, u.clip_planes[6].xyz) - u.clip_planes[6].w; }
    if (u.num_clip_planes > 7u) { cd1.w = dot(pos_world.xyz, u.clip_planes[7].xyz) - u.clip_planes[7].w; }
    out.clip_d0 = cd0;
    out.clip_d1 = cd1;
    return out;
}

fn aastep(t1: f32, dist: f32, aa: f32) -> f32 {
    return smoothstep(t1 - aa, t1 + aa, dist);
}

fn aastep2(t1: f32, t2: f32, dist: f32, aa: f32) -> f32 {
    return smoothstep(t1 - aa, t1 + aa, dist) - smoothstep(t2 - aa, t2 + aa, dist);
}

fn sdf_circle(uv: vec2<f32>) -> f32 {
    return 0.5 - length(uv - vec2<f32>(0.5));
}

fn sdf_rectangle(uv: vec2<f32>, scale: vec2<f32>) -> f32 {
    let s = scale / max(min(abs(scale.x), abs(scale.y)), 1e-6);
    let d = s * max(-uv, uv - vec2<f32>(1.0));
    return -(length(max(vec2<f32>(0.0), d)) + min(0.0, max(d.x, d.y)));
}

fn sdf_rounded_rectangle(uv: vec2<f32>) -> f32 {
    let tl = vec2<f32>(0.2);
    let br = vec2<f32>(0.8);
    let d = max(tl - uv, uv - br);
    return -(length(max(vec2<f32>(0.0), d)) + min(0.0, max(d.x, d.y)) - tl.x);
}

fn sdf_triangle(uv: vec2<f32>) -> f32 {
    let p = uv - vec2<f32>(0.5);
    let m_sqrt_2 = 1.4142135;
    let x = m_sqrt_2 * (p.x - p.y);
    let y = m_sqrt_2 * (p.x + p.y);
    let r1 = max(abs(x), abs(y)) - 1.0 / (2.0 * m_sqrt_2);
    return -max(r1, p.y);
}

// The distance from `uv` to the edge of the marker, positive inside, for the shapes that need no atlas.
fn shape_distance(uv: vec2<f32>, scale: vec2<f32>) -> f32 {
    if (u.sdf_shape == 0u) {
        return sdf_circle(uv);
    } else if (u.sdf_shape == 1u) {
        return sdf_rectangle(uv, scale);
    } else if (u.sdf_shape == 2u) {
        return sdf_rounded_rectangle(uv);
    }
    return sdf_triangle(uv);
}

fn sample_sdf(uv: vec2<f32>) -> f32 {
    return textureSampleLevel(atlas_tex, atlas_samp, uv, 0.0).r;
}

// Opaque markers have exact edges: at each of the four places in a pixel where the graphics card keeps a
// colour and a depth, a marker covers the place or it doesn't. So where markers overlap, the background never
// shows between them, whatever their order. These are the four places, in pixels from the centre of the pixel.
const SAMPLES_X = vec4<f32>(-0.125, 0.375, -0.375, 0.125);
const SAMPLES_Y = vec4<f32>(-0.375, -0.125, 0.125, 0.375);
const SAMPLES_REACH: f32 = 0.4; // the distance of the farthest place from the centre

// How far `uv` lies inside the shape of a marker, in pixels, and negative outside. The stroke isn't part of
// the shape. `ms` is the size of the marker, and `sdf_uv` its place in the atlas.
fn inside_shape(uv: vec2<f32>, ms: vec2<f32>, uvscale: f32, sdf_uv: vec4<f32>) -> f32 {
    if (u.sdf_shape == 3u) {
        let in_marker = clamp(uv, vec2<f32>(0.0), vec2<f32>(1.0));
        let distance = -sample_sdf(mix(sdf_uv.xy, sdf_uv.zw, in_marker)) / max((sdf_uv.z - sdf_uv.x) * u.atlas_size, 1e-4);
        return (distance - length(uv - in_marker)) * uvscale;
    }
    return shape_distance(uv, ms) * uvscale;
}

// `inside_shape` at the four places of the pixel whose centre is at `uv`.
fn inside_shape_4(uv: vec2<f32>, uv_dx: vec2<f32>, uv_dy: vec2<f32>, ms: vec2<f32>, uvscale: f32, sdf_uv: vec4<f32>) -> vec4<f32> {
    let x = uv.x + uv_dx.x * SAMPLES_X + uv_dy.x * SAMPLES_Y;
    let y = uv.y + uv_dx.y * SAMPLES_X + uv_dy.y * SAMPLES_Y;
    if (u.sdf_shape == 0u) {
        let dx = x - 0.5;
        let dy = y - 0.5;
        return (0.5 - sqrt(dx * dx + dy * dy)) * uvscale;
    }
    return vec4<f32>(
        inside_shape(vec2<f32>(x.x, y.x), ms, uvscale, sdf_uv),
        inside_shape(vec2<f32>(x.y, y.y), ms, uvscale, sdf_uv),
        inside_shape(vec2<f32>(x.z, y.z), ms, uvscale, sdf_uv),
        inside_shape(vec2<f32>(x.w, y.w), ms, uvscale, sdf_uv),
    );
}

// `uv_dx` and `uv_dy` are the changes of `in.uv` from one pixel to the next.
fn sprite_color(in: VsOut, uv_dx: vec2<f32>, uv_dy: vec2<f32>) -> vec4<f32> {
    let tex_uv = mix(in.sdf_uv.xy, in.sdf_uv.zw, clamp(in.uv, vec2<f32>(0.0), vec2<f32>(1.0)));

    var sd: f32 = 0.0;
    var aa_radius: f32 = 0.70710678;

    if (u.sdf_shape == 3u) {
        let center_sd = in.distancefield_scale * sample_sdf(tex_uv);
        let uv1x = mix(in.sdf_uv.xy, in.sdf_uv.zw, clamp(in.uv + 0.5 * uv_dx, vec2<f32>(0.0), vec2<f32>(1.0)));
        let uv0x = mix(in.sdf_uv.xy, in.sdf_uv.zw, clamp(in.uv - 0.5 * uv_dx, vec2<f32>(0.0), vec2<f32>(1.0)));
        let dx1 = in.distancefield_scale * sample_sdf(uv1x) - center_sd;
        let dx2 = center_sd - in.distancefield_scale * sample_sdf(uv0x);
        let sqx = 2.0 * max(dx1 * dx1, dx2 * dx2);

        let uv1y = mix(in.sdf_uv.xy, in.sdf_uv.zw, clamp(in.uv + 0.5 * uv_dy, vec2<f32>(0.0), vec2<f32>(1.0)));
        let uv0y = mix(in.sdf_uv.xy, in.sdf_uv.zw, clamp(in.uv - 0.5 * uv_dy, vec2<f32>(0.0), vec2<f32>(1.0)));
        let dy1 = in.distancefield_scale * sample_sdf(uv1y) - center_sd;
        let dy2 = center_sd - in.distancefield_scale * sample_sdf(uv0y);
        let sqy = 2.0 * max(dy1 * dy1, dy2 * dy2);

        aa_radius = max(in.uvscale * 0.70710678 * 1.4142135 * sqrt(sqx + sqy), 0.70710678);
        sd = center_sd;
        if (u.strokewidth > 0.0 || u.glowwidth > 0.0) {
            let bufuv = in.uv - clamp(in.uv, vec2<f32>(0.0), vec2<f32>(1.0));
            sd -= length(bufuv);
        }
    } else {
        sd = shape_distance(in.uv, in.sprite_scale);
    }

    sd *= in.uvscale;
    let sw = u.strokewidth * u.px_per_unit;
    let inside_start = max(-sw, 0.0);
    let inside = aastep(inside_start, sd, aa_radius);

    var final_color = in.color;
    final_color.a *= inside;

    if (sw != 0.0) {
        let lo = min(-sw, 0.0);
        let hi = max(-sw, 0.0);
        let t = aastep2(lo, hi, sd, aa_radius);
        let bg = mix(final_color, vec4<f32>(in.strokecolor.rgb, 0.0), f32(sd < 0.5 * (-sw)));
        final_color = mix(bg, in.strokecolor, t);
    }

    let gw = u.glowwidth * u.px_per_unit;
    if (gw > 0.0) {
        let outside = (abs(sd) - sw) / gw;
        let g_alpha = clamp(1.0 - outside, 0.0, 1.0);
        let g_inside = aastep(-sw, sd, aa_radius);
        final_color = mix(vec4<f32>(u.glowcolor.rgb, u.glowcolor.a * g_alpha), final_color, g_inside);
    }

    return final_color;
}

fn check_clip(in: VsOut) {
    if (u.num_clip_planes > 0u) {
        if (in.clip_d0.x < 0.0 || in.clip_d0.y < 0.0 || in.clip_d0.z < 0.0 || in.clip_d0.w < 0.0 ||
            in.clip_d1.x < 0.0 || in.clip_d1.y < 0.0 || in.clip_d1.z < 0.0 || in.clip_d1.w < 0.0) {
            discard;
        }
    }
}

struct OitOut {
    @location(0) accum: vec4<f32>,
    @location(1) reveal: vec4<f32>,
};

@fragment
fn fs_main(in: VsOut) -> @location(0) vec4<f32> {
    check_clip(in);
    let col = sprite_color(in, dpdx(in.uv), dpdy(in.uv));
    if (col.a <= 0.001) {
        discard;
    }
    return col;
}

struct OpaqueOut {
    @location(0) color: vec4<f32>,
    @builtin(sample_mask) covered: u32,
};

@fragment
fn fs_opaque(in: VsOut) -> OpaqueOut {
    check_clip(in);
    // The stroke lies outside the shape, or inside it if its width is negative.
    let stroke = u.strokewidth * u.px_per_unit;
    let inside = inside_shape_4(in.uv, dpdx(in.uv), dpdy(in.uv), in.sprite_scale, in.uvscale, in.sdf_uv);
    let covers = inside > vec4<f32>(-max(stroke, 0.0));
    if (!any(covers) || in.color.a <= 0.0) {
        discard;
    }
    let one = select(vec4<f32>(0.0), vec4<f32>(1.0), covers);
    let on_stroke = select(vec4<f32>(0.0), one, inside < vec4<f32>(max(-stroke, 0.0)));
    let color = mix(in.color.rgb, in.strokecolor.rgb, dot(on_stroke, vec4<f32>(1.0)) / dot(one, vec4<f32>(1.0)));
    return OpaqueOut(vec4<f32>(color, 1.0), u32(dot(one, vec4<f32>(1.0, 2.0, 4.0, 8.0))));
}

@fragment
fn fs_oit(in: VsOut) -> OitOut {
    check_clip(in);
    let col = sprite_color(in, dpdx(in.uv), dpdy(in.uv));
    if (col.a <= 0.001) {
        discard;
    }
    let z = clamp(in.clip_pos.z, 0.0, 1.0);
    let w = clamp(col.a * max(1e-2, 3e3 * pow(1.0 - z, 3.0)), 1e-2, 3e3);
    return OitOut(
        vec4<f32>(col.rgb * col.a * w, col.a * w),
        vec4<f32>(col.a, col.a, col.a, col.a),
    );
}

@fragment
fn fs_pick(in: VsOut) -> @location(0) vec2<u32> {
    check_clip(in);
    let col = sprite_color(in, dpdx(in.uv), dpdy(in.uv));
    if (col.a <= 0.1) {
        discard;
    }
    return vec2<u32>(u.object_id, in.instance_id);
}
