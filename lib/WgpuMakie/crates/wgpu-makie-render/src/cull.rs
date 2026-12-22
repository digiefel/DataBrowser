//! Leave out what is hidden. A plot of many pieces, such as markers, line segments, the meshes of a mesh
//! scatter plot or the triangles of a mesh, often hides most of them behind the others. So each frame
//! draws such plots in two parts:
//!
//! ```text
//! pieces that were visible ──▶ picture and ──▶ which pieces does it ──▶ the pieces that are ──▶ finished
//! in the last frame            its depth       hide completely?        missing in the picture   picture
//!                                                      │
//!                                                      └──▶ the visible pieces, for the next frame
//! ```
//!
//! A piece is left out only if everything in the rectangle around it is nearer than its nearest point, so
//! the picture is the same as with all pieces. That holds for every size, shape and rotation. Transparent
//! pieces don't hide anything. They are drawn once, after the opaque plots that may hide them.
//!
//! A piece of a mesh is a group of 64 triangles that follow each other in its list of faces, because a test
//! of each triangle would take longer than drawing it. Polygons and surfaces are meshes too.

use crate::gpu_resources::create_buffer_with_data;
use bytemuck::{Pod, Zeroable};
use std::sync::Arc;
use wgpu::util::DeviceExt;

/// A plot with fewer pieces is drawn whole, because the test would take longer than drawing them.
pub const FEWEST_PIECES: u32 = 50_000;
/// The number of triangles in a piece of a mesh, as in `lists.wgsl`.
pub const GROUP_TRIANGLES: u32 = 64;
/// A mesh with fewer groups of triangles is drawn whole.
pub const FEWEST_GROUPS: u32 = 2_000;
/// The number of pieces that a workgroup of `cull.wgsl` tests.
const GROUP: u32 = 1024;
/// The bytes of the arguments of one draw call.
const DRAW: u64 = 20;

/// `Cull` in `cull.wgsl`.
#[repr(C)]
#[derive(Clone, Copy, Pod, Zeroable)]
struct CullUniforms {
    origin: [f32; 2],
    size: [f32; 2],
    mesh_low: [f32; 3],
    count: u32,
    mesh_high: [f32; 3],
    levels: u32,
    transparent: u32,
    _pad: [u32; 3],
}

#[derive(Clone, Copy, PartialEq, Eq)]
pub enum PieceKind {
    Sprites,
    Lines,
    MeshScatter,
    /// Groups of triangles.
    Mesh,
}

/// The pieces of a plot, and the viewport `[x, y, width, height]` that they appear in, in pixels.
pub struct Pieces<'a> {
    pub kind: PieceKind,
    pub count: u32,
    /// How many vertices or indices the graphics card draws for each piece.
    pub vertices: u32,
    /// The corners of all triangles of a mesh.
    pub corners: Option<&'a Arc<[u32]>>,
    pub transparent: bool,
    /// The lowest and highest corner of the box around the mesh of a mesh scatter plot.
    pub mesh_box: [[f32; 3]; 2],
    pub viewport: [f32; 4],
}

#[derive(Clone)]
pub struct CullPipelines {
    test_bgl: wgpu::BindGroupLayout,
    lists_bgl: wgpu::BindGroupLayout,
    farthest_bgl: [wgpu::BindGroupLayout; 2],
    sprites: wgpu::ComputePipeline,
    lines: wgpu::ComputePipeline,
    meshscatter: wgpu::ComputePipeline,
    mesh: wgpu::ComputePipeline,
    places: wgpu::ComputePipeline,
    lists: wgpu::ComputePipeline,
    mesh_places: wgpu::ComputePipeline,
    mesh_lists: wgpu::ComputePipeline,
    farthest: [wgpu::ComputePipeline; 2],
}

impl CullPipelines {
    /// Each kind of plot comes as the code of its shaders, that of its `piece_bounds`, and the layout of its buffers.
    pub fn new(device: &wgpu::Device, [sprites, lines, meshscatter, mesh]: [(&str, &str, &wgpu::BindGroupLayout); 4]) -> Self {
        let layout = |entries: &[(u32, wgpu::BindingType)]| {
            let entries: Vec<_> = entries
                .iter()
                .map(|&(binding, ty)| wgpu::BindGroupLayoutEntry { binding, visibility: wgpu::ShaderStages::COMPUTE, ty, count: None })
                .collect();
            device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor { label: Some("cull"), entries: &entries })
        };
        let buffer = |ty| wgpu::BindingType::Buffer { ty, has_dynamic_offset: false, min_binding_size: None };
        let read = buffer(wgpu::BufferBindingType::Storage { read_only: true });
        let write = buffer(wgpu::BufferBindingType::Storage { read_only: false });
        let texture = |sample_type, multisampled| wgpu::BindingType::Texture { sample_type, view_dimension: wgpu::TextureViewDimension::D2, multisampled };
        let level = texture(wgpu::TextureSampleType::Float { filterable: false }, false);
        let to = wgpu::BindingType::StorageTexture {
            access: wgpu::StorageTextureAccess::WriteOnly,
            format: wgpu::TextureFormat::R32Float,
            view_dimension: wgpu::TextureViewDimension::D2,
        };
        let test_bgl = layout(&[(0, buffer(wgpu::BufferBindingType::Uniform)), (1, level), (2, write), (3, write), (4, write)]);
        let lists_bgl = layout(&[(0, read), (1, read), (2, write), (3, write), (4, write), (5, write)]);
        let farthest_bgl = [layout(&[(0, texture(wgpu::TextureSampleType::Depth, true)), (1, to)]), layout(&[(1, to), (2, level)])];
        let pipeline = |code: &str, entry_point, layouts: &[Option<&wgpu::BindGroupLayout>]| {
            let module = device.create_shader_module(wgpu::ShaderModuleDescriptor { label: Some(entry_point), source: wgpu::ShaderSource::Wgsl(code.into()) });
            let layout = device.create_pipeline_layout(&wgpu::PipelineLayoutDescriptor { label: Some(entry_point), bind_group_layouts: layouts, immediate_size: 0 });
            device.create_compute_pipeline(&wgpu::ComputePipelineDescriptor {
                label: Some(entry_point),
                layout: Some(&layout),
                module: &module,
                entry_point: Some(entry_point),
                compilation_options: Default::default(),
                cache: None,
            })
        };
        let test = |(code, bounds, bgl): (&str, &str, &wgpu::BindGroupLayout)| pipeline(&[code, bounds, include_str!("shaders/cull.wgsl")].concat(), "cs_test", &[Some(bgl), Some(&test_bgl)]);
        let (lists_code, farthest_code) = (include_str!("shaders/lists.wgsl"), include_str!("shaders/farthest.wgsl"));
        Self {
            sprites: test(sprites),
            lines: test(lines),
            meshscatter: test(meshscatter),
            mesh: test(mesh),
            places: pipeline(lists_code, "cs_places", &[Some(&lists_bgl)]),
            lists: pipeline(lists_code, "cs_lists", &[Some(&lists_bgl)]),
            mesh_places: pipeline(lists_code, "cs_mesh_places", &[Some(&lists_bgl)]),
            mesh_lists: pipeline(lists_code, "cs_mesh_lists", &[Some(&lists_bgl), Some(mesh.2)]),
            farthest: [pipeline(farthest_code, "cs_first", &[Some(&farthest_bgl[0])]), pipeline(farthest_code, "cs_next", &[Some(&farthest_bgl[1])])],
            test_bgl,
            lists_bgl,
            farthest_bgl,
        }
    }
}

/// The depth of the picture at smaller sizes, which `cull.wgsl` calls `farthest`.
pub struct Farthest {
    texture: wgpu::Texture,
    view: wgpu::TextureView,
    /// For each level, its size, and what `farthest.wgsl` reads and writes to make it.
    levels: Vec<([u32; 2], wgpu::BindGroup)>,
}

impl Farthest {
    pub fn new(device: &wgpu::Device, pipelines: &CullPipelines, depth: &wgpu::TextureView, width: u32, height: u32) -> Self {
        // With powers of two, a texel of each level covers exactly four of the level before.
        let size = [width, height].map(|side| side.div_ceil(2).next_power_of_two());
        let mip_level_count = size[0].max(size[1]).ilog2() + 1;
        let texture = device.create_texture(&wgpu::TextureDescriptor {
            label: Some("farthest"),
            size: wgpu::Extent3d { width: size[0], height: size[1], depth_or_array_layers: 1 },
            mip_level_count,
            sample_count: 1,
            dimension: wgpu::TextureDimension::D2,
            format: wgpu::TextureFormat::R32Float,
            usage: wgpu::TextureUsages::TEXTURE_BINDING | wgpu::TextureUsages::STORAGE_BINDING,
            view_formats: &[],
        });
        let views: Vec<_> = (0..mip_level_count)
            .map(|level| texture.create_view(&wgpu::TextureViewDescriptor { base_mip_level: level, mip_level_count: Some(1), ..Default::default() }))
            .collect();
        let levels = (0..views.len())
            .map(|level| {
                let texture = |binding, view| wgpu::BindGroupEntry { binding, resource: wgpu::BindingResource::TextureView(view) };
                let from = if level == 0 { texture(0, depth) } else { texture(2, &views[level - 1]) };
                let bind_group = device.create_bind_group(&wgpu::BindGroupDescriptor {
                    label: Some("farthest"),
                    layout: &pipelines.farthest_bgl[level.min(1)],
                    entries: &[from, texture(1, &views[level])],
                });
                (size.map(|side| (side >> level).max(1)), bind_group)
            })
            .collect();
        let view = texture.create_view(&Default::default());
        Self { texture, view, levels }
    }

    pub fn encode(&self, encoder: &mut wgpu::CommandEncoder, pipelines: &CullPipelines) {
        let mut pass = encoder.begin_compute_pass(&wgpu::ComputePassDescriptor { label: Some("farthest"), timestamp_writes: None });
        for (level, ([width, height], bind_group)) in self.levels.iter().enumerate() {
            pass.set_pipeline(&pipelines.farthest[level.min(1)]);
            pass.set_bind_group(0, bind_group, &[]);
            pass.dispatch_workgroups(width.div_ceil(8), height.div_ceil(8), 1);
        }
    }

    pub fn destroy(&self) {
        self.texture.destroy();
    }
}

/// Which pieces of a plot are visible.
pub struct Culled {
    kind: PieceKind,
    count: u32,
    corners: Option<Arc<[u32]>>,
    transparent: bool,
    uniform_buf: wgpu::Buffer,
    bits: [wgpu::Buffer; 3],
    /// The pieces that were visible in the last frame, and those that are missing in this one.
    lists: [wgpu::Buffer; 2],
    draws: wgpu::Buffer,
    test: wgpu::BindGroup,
    make_lists: wgpu::BindGroup,
}

impl Culled {
    /// What is known from the last frame, `old`, stays if the plot still has the same number of pieces and,
    /// for a mesh, the same triangles between its corners.
    /// Otherwise all pieces count as visible, so the first frame draws them all.
    pub fn update(old: Option<Culled>, device: &wgpu::Device, queue: &wgpu::Queue, pipelines: &CullPipelines, farthest: &Farthest, pieces: &Pieces<'_>) -> Self {
        let [x, y, width, height] = pieces.viewport;
        let uniforms = CullUniforms {
            origin: [x, y],
            size: [width, height],
            mesh_low: pieces.mesh_box[0],
            count: pieces.count,
            mesh_high: pieces.mesh_box[1],
            levels: farthest.levels.len() as u32,
            transparent: u32::from(pieces.transparent),
            _pad: [0; 3],
        };
        if let Some(old) = old {
            // The lists of a mesh hold corners, so they are of no use to a mesh with other triangles.
            let same_corners = match (&old.corners, pieces.corners) {
                (Some(old), Some(new)) => Arc::ptr_eq(old, new) || old == new,
                (old, new) => old.is_none() && new.is_none(),
            };
            if same_corners && (old.kind, old.count, old.transparent) == (pieces.kind, pieces.count, pieces.transparent) {
                queue.write_buffer(&old.uniform_buf, 0, bytemuck::bytes_of(&uniforms));
                return old;
            }
            old.destroy();
        }
        let count = pieces.count;
        let words = count.div_ceil(32);
        let storage = wgpu::BufferUsages::STORAGE;
        let uniform_buf = create_buffer_with_data(device, "cull_uniform", wgpu::BufferUsages::UNIFORM, bytemuck::bytes_of(&uniforms));
        let numbers = |label, usage, values: &[u32]| device.create_buffer_init(&wgpu::util::BufferInitDescriptor { label: Some(label), contents: bytemuck::cast_slice(values), usage });
        let ones = vec![u32::MAX; words as usize];
        let bits = [numbers("cull_visible", storage, &ones), numbers("cull_missing", storage, &ones), numbers("cull_counts", storage, &vec![0; 2 * count.div_ceil(GROUP) as usize])];
        // For a mesh, a list holds the corners of the triangles and is an index buffer.
        let (all, usage, draw) = match pieces.corners {
            Some(corners) => {
                let mut all = corners.to_vec();
                all.resize((count * 3 * GROUP_TRIANGLES) as usize, 0);
                let draw = [all.len() as u32, 1, 0, 0, 0];
                (all, wgpu::BufferUsages::INDEX, draw)
            }
            None => ((0..count).collect::<Vec<u32>>(), wgpu::BufferUsages::VERTEX, [pieces.vertices, count, 0, 0, 0]),
        };
        let lists = ["cull_visible_list", "cull_missing_list"].map(|label| numbers(label, storage | usage, &all));
        let draws = numbers("cull_draws", storage | wgpu::BufferUsages::INDIRECT, &[draw, draw].concat());
        let test = device.create_bind_group(&wgpu::BindGroupDescriptor {
            label: Some("cull_test"),
            layout: &pipelines.test_bgl,
            entries: &[
                wgpu::BindGroupEntry { binding: 0, resource: uniform_buf.as_entire_binding() },
                wgpu::BindGroupEntry { binding: 1, resource: wgpu::BindingResource::TextureView(&farthest.view) },
                wgpu::BindGroupEntry { binding: 2, resource: bits[0].as_entire_binding() },
                wgpu::BindGroupEntry { binding: 3, resource: bits[1].as_entire_binding() },
                wgpu::BindGroupEntry { binding: 4, resource: bits[2].as_entire_binding() },
            ],
        });
        let buffers = [&bits[0], &bits[1], &bits[2], &lists[0], &lists[1], &draws];
        let entries: Vec<_> = buffers.iter().zip(0..).map(|(buffer, binding)| wgpu::BindGroupEntry { binding, resource: buffer.as_entire_binding() }).collect();
        let make_lists = device.create_bind_group(&wgpu::BindGroupDescriptor { label: Some("cull_lists"), layout: &pipelines.lists_bgl, entries: &entries });
        Self { kind: pieces.kind, count, corners: pieces.corners.cloned(), transparent: pieces.transparent, uniform_buf, bits, lists, draws, test, make_lists }
    }

    /// Test the pieces against the picture so far. `plot` holds the buffers of the plot.
    pub fn encode(&self, pass: &mut wgpu::ComputePass<'_>, pipelines: &CullPipelines, plot: &wgpu::BindGroup) {
        let groups = self.count.div_ceil(GROUP);
        pass.set_pipeline(match self.kind {
            PieceKind::Sprites => &pipelines.sprites,
            PieceKind::Lines => &pipelines.lines,
            PieceKind::MeshScatter => &pipelines.meshscatter,
            PieceKind::Mesh => &pipelines.mesh,
        });
        pass.set_bind_group(0, plot, &[]);
        pass.set_bind_group(1, &self.test, &[]);
        pass.dispatch_workgroups(groups, 1, 1);
        let is_mesh = self.kind == PieceKind::Mesh;
        pass.set_pipeline(if is_mesh { &pipelines.mesh_places } else { &pipelines.places });
        pass.set_bind_group(0, &self.make_lists, &[]);
        pass.dispatch_workgroups(1, 1, 1);
        if is_mesh {
            pass.set_bind_group(1, plot, &[]);
        }
        pass.set_pipeline(if is_mesh { &pipelines.mesh_lists } else { &pipelines.lists });
        pass.dispatch_workgroups(groups, 1, 1);
    }

    pub fn transparent(&self) -> bool {
        self.transparent
    }

    /// The pieces that were visible in the last frame, for the first part of a frame, or those that are missing.
    pub fn list(&self, missing: bool) -> (&wgpu::Buffer, &wgpu::Buffer, u64) {
        let which = usize::from(missing);
        (&self.lists[which], &self.draws, which as u64 * DRAW)
    }

    pub fn destroy(&self) {
        for buffer in self.bits.iter().chain(&self.lists).chain([&self.uniform_buf, &self.draws]) {
            buffer.destroy();
        }
    }
}
