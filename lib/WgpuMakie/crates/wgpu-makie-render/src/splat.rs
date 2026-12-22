//! Scatter plots of many points: compute shaders put every point into its pixel, and each pixel is
//! then drawn once. `shaders/splat.wgsl` explains the two steps and holds the shaders.

use crate::gpu_resources::create_buffer_with_data;
use bytemuck::{Pod, Zeroable};
use wgpu_makie_proto::{ColorSource, CoordSpace, PlotPayload, PrimitiveKind, ScalarOrBuffer, ScatterData};

/// A plot is drawn this way if it has more points than this number times the pixels of its viewport times
/// the size of a marker in pixels. The time to draw each marker grows with the number of points. The time
/// for this way grows with the pixels that the markers fill, and with how far each pixel has to look. On an
/// M1 Pro, the attractor of the WgpuMakie website takes the same time both ways at 0.040 to 0.046.
const POINTS_PER_PIXEL: f32 = 0.042;
/// How far a marker may reach from the pixel of its centre. `splat.wgsl` keeps the pixels on both sides in 32 bits.
const LARGEST_RADIUS: f32 = 15.0;
/// The pixels along a side of a tile, as in `splat.wgsl`.
const TILE: u32 = 16;
/// The number of points in a workgroup, as in `splat.wgsl`.
const WORKGROUP: u32 = 256;
/// The workgroups in a row of a dispatch. WebGPU allows at most 65,535.
const ROW: u32 = 32_768;

/// `Splat` in `splat.wgsl`.
#[repr(C)]
#[derive(Clone, Copy, PartialEq, Pod, Zeroable)]
struct SplatUniforms {
    origin: [f32; 2],
    size: [f32; 2],
    count: u32,
    row: u32,
    radius: u32,
    columns: u32,
    place_bits: u32,
    tiles_at: u32,
}

#[derive(Clone)]
pub struct SplatPipelines {
    /// The buffers of a plot for the compute shaders, and for the shaders that draw.
    compute_bgl: wgpu::BindGroupLayout,
    draw_bgl: wgpu::BindGroupLayout,
    nearest: wgpu::ComputePipeline,
    index: wgpu::ComputePipeline,
    pub color: wgpu::RenderPipeline,
    pub pick: wgpu::RenderPipeline,
}

impl SplatPipelines {
    /// `sprites` is the layout of the buffers of a scatter plot, which these shaders share with the
    /// ones that draw a marker for each point.
    pub fn new(device: &wgpu::Device, sprites: &wgpu::BindGroupLayout, color_format: wgpu::TextureFormat, samples: u32) -> Self {
        let layout = |label, visibility, read_only| {
            let entry = |binding, ty| wgpu::BindGroupLayoutEntry {
                binding,
                visibility,
                ty: wgpu::BindingType::Buffer { ty, has_dynamic_offset: false, min_binding_size: None },
                count: None,
            };
            let storage = wgpu::BufferBindingType::Storage { read_only };
            device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
                label: Some(label),
                entries: &[entry(0, wgpu::BufferBindingType::Uniform), entry(1, storage), entry(2, storage)],
            })
        };
        let compute_bgl = layout("splat_compute_bgl", wgpu::ShaderStages::COMPUTE, false);
        let draw_bgl = layout("splat_draw_bgl", wgpu::ShaderStages::VERTEX_FRAGMENT, true);
        let shader = device.create_shader_module(wgpu::ShaderModuleDescriptor {
            label: Some("splat"),
            source: wgpu::ShaderSource::Wgsl(concat!(include_str!("shaders/sprites.wgsl"), include_str!("shaders/splat.wgsl")).into()),
        });
        let pipeline_layout = |bgl| {
            device.create_pipeline_layout(&wgpu::PipelineLayoutDescriptor {
                label: Some("splat"),
                bind_group_layouts: &[Some(sprites), Some(bgl)],
                immediate_size: 0,
            })
        };
        let (compute_layout, draw_layout) = (pipeline_layout(&compute_bgl), pipeline_layout(&draw_bgl));
        let compute = |entry_point| {
            device.create_compute_pipeline(&wgpu::ComputePipelineDescriptor {
                label: Some(entry_point),
                layout: Some(&compute_layout),
                module: &shader,
                entry_point: Some(entry_point),
                compilation_options: Default::default(),
                cache: None,
            })
        };
        let draw = |entry_point, format, blend, count| {
            device.create_render_pipeline(&wgpu::RenderPipelineDescriptor {
                label: Some(entry_point),
                layout: Some(&draw_layout),
                vertex: wgpu::VertexState {
                    module: &shader,
                    entry_point: Some("vs_splat"),
                    buffers: &[],
                    compilation_options: Default::default(),
                },
                fragment: Some(wgpu::FragmentState {
                    module: &shader,
                    entry_point: Some(entry_point),
                    targets: &[Some(wgpu::ColorTargetState { format, blend, write_mask: wgpu::ColorWrites::ALL })],
                    compilation_options: Default::default(),
                }),
                primitive: wgpu::PrimitiveState { topology: wgpu::PrimitiveTopology::TriangleStrip, ..Default::default() },
                depth_stencil: Some(wgpu::DepthStencilState {
                    format: wgpu::TextureFormat::Depth32Float,
                    depth_write_enabled: Some(true),
                    depth_compare: Some(wgpu::CompareFunction::LessEqual),
                    stencil: Default::default(),
                    bias: Default::default(),
                }),
                multisample: wgpu::MultisampleState { count, ..Default::default() },
                multiview_mask: None,
                cache: None,
            })
        };
        Self {
            nearest: compute("cs_nearest"),
            index: compute("cs_index"),
            color: draw("fs_splat", color_format, Some(wgpu::BlendState::ALPHA_BLENDING), samples),
            pick: draw("fs_splat_pick", wgpu::TextureFormat::Rg32Uint, None, 1),
            compute_bgl,
            draw_bgl,
        }
    }
}

/// The grid of pixels of one plot.
pub struct Splat {
    uniforms: SplatUniforms,
    /// The number of tiles, each drawn as one instance of a square.
    pub tiles: u32,
    uniform_buf: wgpu::Buffer,
    /// `cells` and `filled` of `splat.wgsl`.
    grid: [wgpu::Buffer; 2],
    compute: wgpu::BindGroup,
    pub draw: wgpu::BindGroup,
}

impl Splat {
    /// The grid for a viewport `[x, y, width, height]` in pixels, kept from `old` if it still fits.
    pub fn update(
        old: Option<Splat>,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        pipelines: &SplatPipelines,
        [x, y, width, height]: [f32; 4],
        count: u32,
        radius: u32,
    ) -> Splat {
        let (columns, rows) = (width.ceil() as u32 + 2 * radius, height.ceil() as u32 + 2 * radius);
        let filled_pixels = columns.div_ceil(32) * rows;
        let tiles = (width.ceil() as u32).div_ceil(TILE) * (height.ceil() as u32).div_ceil(TILE);
        let uniforms = SplatUniforms {
            origin: [x, y],
            size: [width, height],
            count,
            row: ROW * WORKGROUP,
            radius,
            columns,
            // The index of a point plus one takes the other bits.
            place_bits: ((count + 1).leading_zeros() / 2).min(4),
            tiles_at: filled_pixels,
        };
        let pixels = 8 * columns as u64 * rows as u64;
        if let Some(mut old) = old {
            if old.grid[0].size() == pixels && old.uniforms.columns == columns {
                if old.uniforms != uniforms {
                    old.uniforms = uniforms;
                    queue.write_buffer(&old.uniform_buf, 0, bytemuck::bytes_of(&uniforms));
                }
                return old;
            }
            old.destroy();
        }
        let buffer = |label, size| {
            device.create_buffer(&wgpu::BufferDescriptor {
                label: Some(label),
                size,
                usage: wgpu::BufferUsages::STORAGE | wgpu::BufferUsages::COPY_DST,
                mapped_at_creation: false,
            })
        };
        let filled = 4 * (filled_pixels + tiles) as u64;
        let grid = [buffer("splat_cells", pixels), buffer("splat_filled", filled)];
        let uniform_buf = create_buffer_with_data(device, "splat_uniform", wgpu::BufferUsages::UNIFORM, bytemuck::bytes_of(&uniforms));
        let bind = |layout| {
            let buffers = [&uniform_buf, &grid[0], &grid[1]];
            let entries: Vec<_> = (0..)
                .zip(buffers)
                .map(|(binding, buffer)| wgpu::BindGroupEntry { binding, resource: buffer.as_entire_binding() })
                .collect();
            device.create_bind_group(&wgpu::BindGroupDescriptor { label: Some("splat"), layout, entries: &entries })
        };
        let (compute, draw) = (bind(&pipelines.compute_bgl), bind(&pipelines.draw_bgl));
        Splat { uniforms, tiles, uniform_buf, grid, compute, draw }
    }

    /// Put every point into its pixel. `points` binds the buffers of the scatter plot.
    pub fn encode(&self, encoder: &mut wgpu::CommandEncoder, pipelines: &SplatPipelines, points: &wgpu::BindGroup) {
        for buffer in &self.grid {
            encoder.clear_buffer(buffer, 0, None);
        }
        let groups = self.uniforms.count.div_ceil(WORKGROUP);
        let mut pass = encoder.begin_compute_pass(&wgpu::ComputePassDescriptor { label: Some("splat"), timestamp_writes: None });
        pass.set_bind_group(0, points, &[]);
        pass.set_bind_group(1, &self.compute, &[]);
        for pipeline in [&pipelines.nearest, &pipelines.index] {
            pass.set_pipeline(pipeline);
            pass.dispatch_workgroups(groups.min(ROW), groups.div_ceil(ROW), 1);
        }
    }

    pub fn destroy(&self) {
        self.uniform_buf.destroy();
        self.grid.iter().for_each(wgpu::Buffer::destroy);
    }
}

/// For a scatter plot of many points, how far each marker reaches from the pixel of its centre, in
/// pixels. `None` for a plot that is drawn marker by marker: one where that is faster, one whose markers
/// are large or differ in shape or size, or one where a marker lets those behind it show. `width` and
/// `height` are the size of the viewport in pixels.
pub fn splat_radius(payload: &PlotPayload, opaque: bool, px_per_unit: f32, [width, height]: [f32; 2]) -> Option<u32> {
    let PrimitiveKind::Scatter(d) = &payload.primitive else { return None };
    let same = |value: &ScalarOrBuffer| !matches!(value, ScalarOrBuffer::Buffer { .. });
    let alike = [&d.quad_scale, &d.quad_offset, &d.marker_offset, &d.rotation, &d.sdf_uv].into_iter().all(same);
    let flat = payload.markerspace == CoordSpace::Pixel && !d.transform_marker;
    if payload.transparency || !opaque || !alike || !flat {
        return None;
    }
    let [marker_width, marker_height] = match &d.quad_scale {
        ScalarOrBuffer::Scalar1(side) => [*side; 2],
        ScalarOrBuffer::Scalar2(sides) => *sides,
        _ => return None,
    };
    // Half a diagonal, for a marker that is rotated. The samples of a pixel and the place of the centre in its pixel add 1.3.
    let half = 0.5 * (marker_width * d.f32c_scale[0]).hypot(marker_height * d.f32c_scale[1]);
    let turned = !matches!(&d.rotation, ScalarOrBuffer::Scalar4([x, y, z, _]) if *x == 0.0 && *y == 0.0 && *z == 0.0);
    let half = if turned { half } else { 0.5 * (marker_width * d.f32c_scale[0]).abs().max((marker_height * d.f32c_scale[1]).abs()) };
    let half = (half + d.strokewidth.max(0.0)) * px_per_unit;
    let radius = (half + 1.3).ceil();
    let points = d.positions.len as f32 / 3.0;
    (points > POINTS_PER_PIXEL * width * height * 2.0 * half && radius <= LARGEST_RADIUS).then_some(radius as u32)
}

/// Whether each marker of a scatter plot hides what is behind it. A colour that is fully transparent,
/// such as Makie's default for missing values, also counts: its points are left out.
pub fn is_opaque(d: &ScatterData) -> bool {
    let shown_or_hidden = |color: &[f32; 4]| color[3] >= 1.0 || color[3] <= 0.0;
    let colors = match &d.colors {
        ColorSource::Uniform { rgba } => rgba[3] >= 1.0,
        ColorSource::PerVertexRgba { data } => data.as_f32().is_ok_and(|c| c.chunks_exact(4).all(|c| c[3] >= 1.0)),
        ColorSource::PerVertexScalar { .. } => d.colormap.as_ref().is_some_and(|map| {
            map.rgba.bytes.chunks_exact(4).all(|c| c[3] == 255) && [&map.lowclip, &map.highclip, &map.nan_color].into_iter().all(shown_or_hidden)
        }),
        ColorSource::Texture2D { .. } => false,
    };
    let stroke = d.strokewidth == 0.0 || matches!(&d.strokecolor, ColorSource::Uniform { rgba } if rgba[3] >= 1.0);
    colors && stroke && d.glowwidth <= 0.0
}
