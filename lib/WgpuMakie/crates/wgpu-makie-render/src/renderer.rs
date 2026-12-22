//! Core `wgpu` 30 2D+3D Makie renderer, GPU ID picking pass, and offscreen RGBA8 readback.

use crate::gpu_resources::{
    build_plot_gpu, create_atlas_texture, create_buffer_with_data, create_dummy_rgba_texture,
    create_dummy_storage, decode_atlas_patch_f16_bytes, pad_vec3_to_vec4, screen_lengths,
    CachedPlotGpu, GpuPlotRecord, GpuResourceCache,
};
use crate::cull::{CullPipelines, Culled, Farthest, PieceKind, Pieces, FEWEST_PIECES};
use crate::uniforms::{
    LinesUniforms, MeshScatterUniforms, MeshScatterVertex, MeshUniforms, MeshVertex,
    SpritesUniforms, VolumeUniforms,
};
use glam::{Mat3, Mat4};
use std::collections::HashMap;
use thiserror::Error;
use wgpu_makie_proto::{ColorSource, LinesData, PrimitiveKind, ScalarOrBuffer};
use wgpu_makie_scene::{resolve_scene_lights, space_matrices, LineView, PlotEntry, SceneGraph};

#[derive(Debug, Error)]
pub enum RenderError {
    #[error("no suitable GPU adapter found")]
    NoAdapter,
    #[error("wgpu device request failed: {0}")]
    DeviceRequest(String),
    #[error("buffer map failed")]
    BufferMap,
}

const MSAA_SAMPLES: u32 = 4;
const SPRITES_WGSL: &str = concat!(include_str!("shaders/samples.wgsl"), include_str!("shaders/sprites.wgsl"));
const LINES_WGSL: &str = concat!(include_str!("shaders/samples.wgsl"), include_str!("shaders/lines.wgsl"));
const MESH_WGSL: &str = include_str!("shaders/mesh.wgsl");
const MESHSCATTER_WGSL: &str = include_str!("shaders/meshscatter.wgsl");

#[derive(Clone)]
struct PipelinePair {
    color: wgpu::RenderPipeline,
    oit: wgpu::RenderPipeline,
    pick: wgpu::RenderPipeline,
    bgl: wgpu::BindGroupLayout,
}

/// The shader modules and render pipelines of a [`WgpuRenderer`], for one device and one color
/// format. Renderers on the same device can share them: a clone refers to the same GPU objects.
///
/// In a browser, WebKit keeps part of the memory of each shader module and pipeline until the page
/// closes, even after the device is destroyed, so a page makes these once and gives them to every
/// renderer.
#[derive(Clone)]
pub struct RenderPipelines {
    color_format: wgpu::TextureFormat,
    lines: PipelinePair,
    /// Draws lines whose colours are opaque.
    opaque_lines: wgpu::RenderPipeline,
    sprites: PipelinePair,
    /// Draws a marker for each point of a scatter plot whose markers are opaque.
    opaque_sprites: wgpu::RenderPipeline,
    cull: CullPipelines,
    mesh: PipelinePair,
    /// Draws meshes whose colours are opaque and that no clip plane cuts. `opaque_meshscatter` does the same for mesh scatter plots.
    opaque_mesh: wgpu::RenderPipeline,
    meshscatter: PipelinePair,
    opaque_meshscatter: wgpu::RenderPipeline,
    volume: PipelinePair,
    oit_composite_pipeline: wgpu::RenderPipeline,
    oit_composite_bgl: wgpu::BindGroupLayout,
}

impl RenderPipelines {
    /// Compile the shaders and make the pipelines that draw into textures of `color_format`.
    pub fn new(device: &wgpu::Device, color_format: wgpu::TextureFormat) -> Self {
        let (oit_composite_pipeline, oit_composite_bgl) =
            create_oit_composite_pipeline(device, color_format);
        let lines = create_lines_pipelines(device, color_format);
        let sprites = create_sprites_pipelines(device, color_format);
        let mesh = create_mesh_pipelines(device, color_format);
        let meshscatter = create_meshscatter_pipelines(device, color_format);
        let cull = CullPipelines::new(
            device,
            [
                (SPRITES_WGSL, include_str!("shaders/sprites_bounds.wgsl"), &sprites.bgl),
                (LINES_WGSL, include_str!("shaders/lines_bounds.wgsl"), &lines.bgl),
                (MESHSCATTER_WGSL, include_str!("shaders/meshscatter_bounds.wgsl"), &meshscatter.bgl),
            ],
        );
        Self {
            color_format,
            opaque_lines: create_opaque_pipeline(device, "opaque_lines", LINES_WGSL, &lines.bgl, color_format, &[Some(piece_layout(&PIECE_AT_0))], wgpu::PrimitiveTopology::TriangleStrip),
            lines,
            opaque_sprites: create_opaque_pipeline(device, "opaque_sprites", SPRITES_WGSL, &sprites.bgl, color_format, &[Some(piece_layout(&PIECE_AT_0))], wgpu::PrimitiveTopology::TriangleStrip),
            sprites,
            cull,
            opaque_mesh: create_opaque_pipeline(device, "opaque_mesh", MESH_WGSL, &mesh.bgl, color_format, &[Some(mesh_vertex_layout())], wgpu::PrimitiveTopology::TriangleList),
            mesh,
            opaque_meshscatter: create_opaque_pipeline(device, "opaque_meshscatter", MESHSCATTER_WGSL, &meshscatter.bgl, color_format, &[Some(meshscatter_vertex_layout()), Some(piece_layout(&PIECE_AT_3))], wgpu::PrimitiveTopology::TriangleList),
            meshscatter,
            volume: create_volume_pipelines(device, color_format),
            oit_composite_pipeline,
            oit_composite_bgl,
        }
    }

    /// The color format of the textures that the pipelines draw into.
    pub fn color_format(&self) -> wgpu::TextureFormat {
        self.color_format
    }
}

pub struct WgpuRenderer {
    pipelines: RenderPipelines,
    oit_accum_tex: Option<(u32, u32, wgpu::Texture, wgpu::TextureView)>,
    oit_reveal_tex: Option<(u32, u32, wgpu::Texture, wgpu::TextureView)>,
    oit_composite_bg: Option<wgpu::BindGroup>,
    linear_sampler: wgpu::Sampler,
    nearest_sampler: wgpu::Sampler,
    dummy_storage: wgpu::Buffer,
    dummy_rgba_tex: (wgpu::Texture, wgpu::TextureView),
    atlas_tex: (wgpu::Texture, wgpu::TextureView),
    atlas_size: u32,
    plot_offset_px: [f32; 2],
    plot_clip_rect_px: Option<[f32; 4]>,
    msaa_color_tex: Option<(u32, u32, wgpu::Texture, wgpu::TextureView)>,
    depth_tex: Option<(u32, u32, wgpu::Texture, wgpu::TextureView)>,
    pick_color_tex: Option<(u32, u32, wgpu::Texture, wgpu::TextureView)>,
    pick_depth_tex: Option<(u32, u32, wgpu::Texture, wgpu::TextureView)>,
    cache: GpuResourceCache,
    /// The plots that leave out their hidden pieces, as `cull.rs` describes.
    culled: HashMap<u64, Culled>,
    /// The depth of the picture at smaller sizes, for a picture of the given size.
    farthest: Option<([u32; 2], Farthest)>,
    /// The numbers 0, 1, 2, …: the pieces of a plot that is drawn whole.
    all_pieces: wgpu::Buffer,
    /// Maps `(plot_id -> object_id)` (`1..=N`) and back for GPU picking.
    id_to_obj: HashMap<u64, u32>,
    obj_to_id: Vec<u64>,
}

impl WgpuRenderer {
    /// A renderer with pipelines of its own, which draws into textures of `color_format`.
    pub fn new(
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        color_format: wgpu::TextureFormat,
    ) -> Self {
        Self::with_pipelines(device, queue, RenderPipelines::new(device, color_format))
    }

    /// Free the graphics memory of the textures and buffers of the renderer and of its plots at once,
    /// leaving the pipelines, which other renderers may share. A browser frees them only when its
    /// garbage collector collects them. The renderer draws nothing afterwards.
    pub fn destroy(&mut self) {
        for (_, record) in self.cache.plots.drain() {
            record.gpu.destroy();
        }
        for (_, culled) in self.culled.drain() {
            culled.destroy();
        }
        if let Some((_, farthest)) = self.farthest.take() {
            farthest.destroy();
        }
        self.all_pieces.destroy();
        for texture in [
            self.oit_accum_tex.take(),
            self.oit_reveal_tex.take(),
            self.msaa_color_tex.take(),
            self.depth_tex.take(),
            self.pick_color_tex.take(),
            self.pick_depth_tex.take(),
        ]
        .into_iter()
        .flatten()
        {
            texture.2.destroy();
        }
        self.oit_composite_bg = None;
        self.atlas_tex.0.destroy();
        self.dummy_rgba_tex.0.destroy();
        self.dummy_storage.destroy();
    }

    /// A renderer that draws with `pipelines`, made on the same `device`.
    pub fn with_pipelines(
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        pipelines: RenderPipelines,
    ) -> Self {
        let linear_sampler = device.create_sampler(&wgpu::SamplerDescriptor {
            label: Some("linear_sampler"),
            address_mode_u: wgpu::AddressMode::ClampToEdge,
            address_mode_v: wgpu::AddressMode::ClampToEdge,
            mag_filter: wgpu::FilterMode::Linear,
            min_filter: wgpu::FilterMode::Linear,
            ..Default::default()
        });
        let nearest_sampler = device.create_sampler(&wgpu::SamplerDescriptor {
            label: Some("nearest_sampler"),
            address_mode_u: wgpu::AddressMode::ClampToEdge,
            address_mode_v: wgpu::AddressMode::ClampToEdge,
            mag_filter: wgpu::FilterMode::Nearest,
            min_filter: wgpu::FilterMode::Nearest,
            ..Default::default()
        });
        let dummy_storage = create_dummy_storage(device, "shared_dummy_storage");
        let dummy_rgba_tex = create_dummy_rgba_texture(device, queue);
        let atlas_size = 2048u32;
        let atlas_tex = create_atlas_texture(device, queue, atlas_size);


        Self {
            pipelines,
            oit_accum_tex: None,
            oit_reveal_tex: None,
            oit_composite_bg: None,
            linear_sampler,
            nearest_sampler,
            dummy_storage,
            dummy_rgba_tex,
            atlas_tex,
            atlas_size,
            plot_offset_px: [0.0, 0.0],
            plot_clip_rect_px: None,
            msaa_color_tex: None,
            depth_tex: None,
            pick_color_tex: None,
            pick_depth_tex: None,
            cache: GpuResourceCache::default(),
            culled: HashMap::new(),
            farthest: None,
            all_pieces: create_all_pieces(device, 1024),
            id_to_obj: HashMap::new(),
            obj_to_id: Vec::new(),
        }
    }

    pub fn color_format(&self) -> wgpu::TextureFormat {
        self.pipelines.color_format
    }

    /// Set the physical bottom-left pixel offset `[x, y_bottom]` of the plot region inside the surface.
    pub fn set_plot_offset_px(&mut self, offset_px: [f32; 2]) {
        self.plot_offset_px = offset_px;
    }

    /// Set an optional physical top-left clip rectangle `[x, y_top, w, h]` for the central plot pane.
    pub fn set_plot_clip_rect_px(&mut self, clip_rect_px: Option<[f32; 4]>) {
        self.plot_clip_rect_px = clip_rect_px;
    }

    fn scene_viewport_and_scissor(
        &self,
        graph: &SceneGraph,
        scene: &wgpu_makie_proto::SceneState,
        fb_width: u32,
        fb_height: u32,
    ) -> Option<([f32; 4], [u32; 4])> {
        let ppu = graph.px_per_unit.max(0.5);
        let vw = (scene.viewport[2] * ppu).round().max(1.0);
        let vh = (scene.viewport[3] * ppu).round().max(1.0);
        let fb_w = fb_width.max(1) as f32;
        let fb_h = fb_height.max(1) as f32;

        let (vx, vy_top, clip) = if let Some([cx, cy_top, cw, ch]) = self.plot_clip_rect_px {
            let root_h_px = graph
                .scenes
                .values()
                .find(|s| s.state.parent.is_none())
                .map(|s| (s.state.viewport[3] * ppu).round().max(1.0))
                .unwrap_or(ch.max(1.0));
            let vx = (cx + scene.viewport[0] * ppu).round();
            let vy_top = (cy_top + root_h_px - (scene.viewport[1] * ppu + vh)).round();
            let c_x0 = cx.max(0.0);
            let c_y0 = cy_top.max(0.0);
            let c_x1 = (cx + cw.max(0.0)).min(fb_w);
            let c_y1 = (cy_top + ch.max(0.0)).min(fb_h);
            (vx, vy_top, [c_x0, c_y0, c_x1, c_y1])
        } else {
            let vx = (self.plot_offset_px[0] + scene.viewport[0] * ppu).round();
            let makie_y = self.plot_offset_px[1] + scene.viewport[1] * ppu;
            let vy_top = (fb_h - (makie_y + vh)).round();
            (vx, vy_top, [0.0, 0.0, fb_w, fb_h])
        };

        let sx0 = vx.max(clip[0]).ceil();
        let sy0 = vy_top.max(clip[1]).ceil();
        let sx1 = (vx + vw).min(clip[2]).floor();
        let sy1 = (vy_top + vh).min(clip[3]).floor();
        if sx1 <= sx0 || sy1 <= sy0 || sx0 >= fb_w || sy0 >= fb_h {
            return None;
        }

        // wgpu validates viewport origin/extent inside [0..fb_w, 0..fb_h]; keep scale un-squished by
        // only clamping when the scene starts near or outside the edge.
        let vx_c = vx.clamp(0.0, (fb_w - 1.0).max(0.0));
        let vy_c = vy_top.clamp(0.0, (fb_h - 1.0).max(0.0));
        let vw_c = if vx < 0.0 { vw + vx } else { vw }.min(fb_w - vx_c).max(1.0);
        let vh_c = if vy_top < 0.0 { vh + vy_top } else { vh }.min(fb_h - vy_c).max(1.0);

        Some((
            [vx_c, vy_c, vw_c, vh_c],
            [
                sx0 as u32,
                sy0 as u32,
                (sx1 - sx0).max(1.0) as u32,
                (sy1 - sy0).max(1.0) as u32,
            ],
        ))
    }

    /// Sync pending glyph atlas patches and plot GPU buffers with `SceneGraph`.
    pub fn prepare(
        &mut self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        graph: &mut SceneGraph,
        fb_width: u32,
        fb_height: u32,
    ) {
        let req_atlas = graph.atlas_size[0].max(16);
        if graph.atlas_size[0] >= 16 && req_atlas != self.atlas_size {
            self.atlas_size = req_atlas;
            self.atlas_tex = create_atlas_texture(device, queue, req_atlas);
            for rec in self.cache.plots.values_mut() {
                if let CachedPlotGpu::Sprites { bind_group, .. } = &mut rec.gpu {
                    *bind_group = None;
                }
            }
        }
        for patch in graph.pending_atlas_patches.drain(..) {
            let f16_bytes = decode_atlas_patch_f16_bytes(&patch.data);
            if f16_bytes.len() == (patch.width * patch.height * 2) as usize {
                queue.write_texture(
                    wgpu::TexelCopyTextureInfo {
                        texture: &self.atlas_tex.0,
                        mip_level: 0,
                        origin: wgpu::Origin3d {
                            x: patch.x,
                            y: patch.y,
                            z: 0,
                        },
                        aspect: wgpu::TextureAspect::All,
                    },
                    &f16_bytes,
                    wgpu::TexelCopyBufferLayout {
                        offset: 0,
                        bytes_per_row: Some(patch.width * 2),
                        rows_per_image: Some(patch.height),
                    },
                    wgpu::Extent3d {
                        width: patch.width,
                        height: patch.height,
                        depth_or_array_layers: 1,
                    },
                );
            }
        }

        // Remove deleted plots
        self.cache.plots.retain(|id, _| graph.plots.contains_key(id));

        // Rebuild object_id mapping
        self.id_to_obj.clear();
        self.obj_to_id.clear();
        self.obj_to_id.push(0); // object_id 0 = empty background
        for &pid in &graph.plot_order {
            let oid = self.obj_to_id.len() as u32;
            self.obj_to_id.push(pid);
            self.id_to_obj.insert(pid, oid);
        }

        // Build or refresh plot GPU state (reusing GPU buffers in-place on 60Hz streaming when size matches)
        for &pid in &graph.plot_order {
            let entry = &graph.plots[&pid];
            if let Some(rec) = self.cache.plots.get_mut(&pid) {
                if rec.revision == entry.revision {
                    continue;
                }
                if try_stream_update_in_place(queue, rec, entry) {
                    continue;
                }
            }
            let gpu = build_plot_gpu(
                device,
                queue,
                &self.dummy_storage,
                &self.dummy_rgba_tex.1,
                &self.linear_sampler,
                &self.nearest_sampler,
                entry,
            );
            self.cache.plots.insert(
                pid,
                GpuPlotRecord {
                    revision: entry.revision,
                    gpu,
                },
            );
        }

        // Ensure 4x MSAA color, depth, and WBOIT targets exist for fb_width x fb_height
        let w = fb_width.max(1);
        let h = fb_height.max(1);
        if self
            .msaa_color_tex
            .as_ref()
            .is_none_or(|(mw, mh, _, _)| *mw != w || *mh != h)
        {
            let tex = device.create_texture(&wgpu::TextureDescriptor {
                label: Some("main_msaa_color"),
                size: wgpu::Extent3d {
                    width: w,
                    height: h,
                    depth_or_array_layers: 1,
                },
                mip_level_count: 1,
                sample_count: MSAA_SAMPLES,
                dimension: wgpu::TextureDimension::D2,
                format: self.pipelines.color_format,
                usage: wgpu::TextureUsages::RENDER_ATTACHMENT,
                view_formats: &[],
            });
            let view = tex.create_view(&Default::default());
            self.msaa_color_tex = Some((w, h, tex, view));
        }
        if self
            .depth_tex
            .as_ref()
            .is_none_or(|(dw, dh, _, _)| *dw != w || *dh != h)
        {
            let tex = device.create_texture(&wgpu::TextureDescriptor {
                label: Some("main_depth"),
                size: wgpu::Extent3d {
                    width: w,
                    height: h,
                    depth_or_array_layers: 1,
                },
                mip_level_count: 1,
                sample_count: MSAA_SAMPLES,
                dimension: wgpu::TextureDimension::D2,
                format: wgpu::TextureFormat::Depth32Float,
                usage: wgpu::TextureUsages::RENDER_ATTACHMENT | wgpu::TextureUsages::TEXTURE_BINDING,
                view_formats: &[],
            });
            let view = tex.create_view(&Default::default());
            self.depth_tex = Some((w, h, tex, view));
        }

        // The targets of transparent plots take 48 bytes for each pixel, so a figure without such plots does without.
        let transparent = graph.plots.values().any(|entry| entry.payload.visible && entry.payload.transparency);
        if transparent
            && self
                .oit_accum_tex
                .as_ref()
                .is_none_or(|(aw, ah, _, _)| *aw != w || *ah != h)
        {
            let accum_tex = device.create_texture(&wgpu::TextureDescriptor {
                label: Some("wboit_accum"),
                size: wgpu::Extent3d {
                    width: w,
                    height: h,
                    depth_or_array_layers: 1,
                },
                mip_level_count: 1,
                sample_count: MSAA_SAMPLES,
                dimension: wgpu::TextureDimension::D2,
                format: wgpu::TextureFormat::Rgba16Float,
                usage: wgpu::TextureUsages::RENDER_ATTACHMENT | wgpu::TextureUsages::TEXTURE_BINDING,
                view_formats: &[],
            });
            let accum_view = accum_tex.create_view(&Default::default());
            let reveal_tex = device.create_texture(&wgpu::TextureDescriptor {
                label: Some("wboit_reveal"),
                size: wgpu::Extent3d {
                    width: w,
                    height: h,
                    depth_or_array_layers: 1,
                },
                mip_level_count: 1,
                sample_count: MSAA_SAMPLES,
                dimension: wgpu::TextureDimension::D2,
                format: wgpu::TextureFormat::Rgba8Unorm,
                usage: wgpu::TextureUsages::RENDER_ATTACHMENT | wgpu::TextureUsages::TEXTURE_BINDING,
                view_formats: &[],
            });
            let reveal_view = reveal_tex.create_view(&Default::default());
            let bg = device.create_bind_group(&wgpu::BindGroupDescriptor {
                label: Some("wboit_composite_bg"),
                layout: &self.pipelines.oit_composite_bgl,
                entries: &[
                    wgpu::BindGroupEntry {
                        binding: 0,
                        resource: wgpu::BindingResource::TextureView(&accum_view),
                    },
                    wgpu::BindGroupEntry {
                        binding: 1,
                        resource: wgpu::BindingResource::TextureView(&reveal_view),
                    },
                ],
            });
            self.oit_accum_tex = Some((w, h, accum_tex, accum_view));
            self.oit_reveal_tex = Some((w, h, reveal_tex, reveal_view));
            self.oit_composite_bg = Some(bg);
        }

        // Update per-plot uniforms & bind groups
        self.update_plot_uniforms(device, queue, graph);
        self.update_culled(device, queue, graph, w, h);
    }

    /// Find the plots that have enough pieces to leave out the hidden ones, and get their buffers ready.
    fn update_culled(&mut self, device: &wgpu::Device, queue: &wgpu::Queue, graph: &SceneGraph, w: u32, h: u32) {
        let mut most_pieces = 0;
        let mut found = Vec::new();
        for (&pid, entry) in &graph.plots {
            let Some(rec) = self.cache.plots.get(&pid) else { continue };
            let transparent = entry.payload.transparency;
            let (kind, count, vertices, can_leave_out, mesh_box) = match &rec.gpu {
                CachedPlotGpu::Sprites { instance_count, opaque, .. } => (PieceKind::Sprites, *instance_count, 4, *opaque || transparent, [[0.0; 3]; 2]),
                CachedPlotGpu::Lines { uploaded_idx_count, opaque, .. } => {
                    let segments = matches!(&entry.payload.primitive, PrimitiveKind::Lines(line) if line.is_segments);
                    (PieceKind::Lines, segment_count(*uploaded_idx_count, segments), 4, *opaque || transparent, [[0.0; 3]; 2])
                }
                CachedPlotGpu::MeshScatter { instance_count, index_count, opaque, mesh_box, .. } => {
                    (PieceKind::MeshScatter, *instance_count, *index_count, *opaque || transparent, *mesh_box)
                }
                _ => continue,
            };
            most_pieces = most_pieces.max(count);
            let scene = graph.scenes.get(&entry.payload.scene_id).map(|node| &node.state);
            let Some(scene) = scene.filter(|scene| scene.visible && entry.payload.visible) else { continue };
            let Some((viewport, _)) = self.scene_viewport_and_scissor(graph, scene, w, h) else { continue };
            if can_leave_out && count >= FEWEST_PIECES {
                found.push((pid, Pieces { kind, count, vertices, transparent, mesh_box, viewport }));
            }
        }
        if self.all_pieces.size() < 4 * u64::from(most_pieces) {
            self.all_pieces.destroy();
            self.all_pieces = create_all_pieces(device, most_pieces.next_power_of_two());
        }
        let mut old = std::mem::take(&mut self.culled);
        if !found.is_empty() {
            let depth = self.depth_tex.as_ref().unwrap();
            if self.farthest.as_ref().is_none_or(|(size, _)| *size != [w, h]) {
                // What the plots know of the last frame belongs to a picture of another size.
                for (_, culled) in old.drain() {
                    culled.destroy();
                }
                if let Some((_, farthest)) = self.farthest.take() {
                    farthest.destroy();
                }
                self.farthest = Some(([w, h], Farthest::new(device, &self.pipelines.cull, &depth.3, w, h)));
            }
            let (_, farthest) = self.farthest.as_ref().unwrap();
            for (pid, pieces) in found {
                self.culled.insert(pid, Culled::update(old.remove(&pid), device, queue, &self.pipelines.cull, farthest, &pieces));
            }
        }
        for culled in old.values() {
            culled.destroy();
        }
    }

    /// Whether a plot of `scenes` leaves out its hidden pieces, among the opaque plots or the transparent ones.
    fn has_culled(&self, graph: &SceneGraph, scenes: &[u64], transparent: bool) -> bool {
        self.culled.iter().any(|(pid, culled)| culled.transparent() == transparent && scenes.contains(&graph.plots[pid].payload.scene_id))
    }

    /// Find the pieces that the picture so far hides, for all plots of `scenes`.
    fn encode_culling(&self, encoder: &mut wgpu::CommandEncoder, graph: &SceneGraph, scenes: &[u64]) {
        let Some((_, farthest)) = &self.farthest else { return };
        farthest.encode(encoder, &self.pipelines.cull);
        let mut pass = encoder.begin_compute_pass(&wgpu::ComputePassDescriptor { label: Some("cull"), timestamp_writes: None });
        for (pid, culled) in &self.culled {
            if !scenes.contains(&graph.plots[pid].payload.scene_id) {
                continue;
            }
            if let Some(
                CachedPlotGpu::Sprites { bind_group: Some(plot), .. }
                | CachedPlotGpu::Lines { bind_group: Some(plot), .. }
                | CachedPlotGpu::MeshScatter { bind_group: Some(plot), .. },
            ) = self.cache.plots.get(pid).map(|rec| &rec.gpu)
            {
                culled.encode(&mut pass, &self.pipelines.cull, plot);
            }
        }
    }

    fn update_plot_uniforms(
        &mut self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        graph: &SceneGraph,
    ) {
        for &pid in &graph.plot_order {
            let entry = &graph.plots[&pid];
            let Some(scene_node) = graph.scenes.get(&entry.payload.scene_id) else {
                continue;
            };
            let scene = &scene_node.state;
            let obj_id = self.id_to_obj.get(&pid).copied().unwrap_or(0);
            let rec = self.cache.plots.get_mut(&pid).unwrap();
            update_one_plot(
                device,
                queue,
                entry,
                scene,
                obj_id,
                graph.px_per_unit,
                self.atlas_size,
                &self.pipelines.lines.bgl,
                &self.pipelines.sprites.bgl,
                &self.pipelines.mesh.bgl,
                &self.pipelines.meshscatter.bgl,
                &self.pipelines.volume.bgl,
                &self.linear_sampler,
                &self.nearest_sampler,
                &self.dummy_rgba_tex.1,
                &self.atlas_tex.1,
                &mut rec.gpu,
            );
        }
    }

    fn scene_draws_mode(
        &self,
        graph: &SceneGraph,
        sid: u64,
        fb_width: u32,
        fb_height: u32,
        mode: RenderMode,
    ) -> bool {
        let Some(scene_node) = graph.scenes.get(&sid) else {
            return false;
        };
        let scene = &scene_node.state;
        if !scene.visible {
            return false;
        }
        if self
            .scene_viewport_and_scissor(graph, scene, fb_width, fb_height)
            .is_none()
        {
            return false;
        }
        graph.plot_order.iter().any(|pid| {
            let entry = &graph.plots[pid];
            if entry.payload.scene_id != sid || !entry.payload.visible {
                return false;
            }
            match mode {
                RenderMode::Opaque if entry.payload.transparency => return false,
                RenderMode::Oit if !entry.payload.transparency => return false,
                RenderMode::Pick if !entry.payload.inspectable => return false,
                _ => {}
            }
            let Some(rec) = self.cache.plots.get(pid) else {
                return false;
            };
            match &rec.gpu {
                CachedPlotGpu::Lines {
                    bind_group: Some(_),
                    uploaded_idx_count,
                    ..
                } => {
                    let is_seg = matches!(&entry.payload.primitive, PrimitiveKind::Lines(line) if line.is_segments);
                    segment_count(*uploaded_idx_count, is_seg) > 0
                }
                CachedPlotGpu::Sprites {
                    bind_group: Some(_),
                    instance_count,
                    ..
                } => *instance_count > 0,
                CachedPlotGpu::Mesh {
                    index_count,
                    bind_group: Some(_),
                    ..
                } => *index_count > 0,
                CachedPlotGpu::MeshScatter {
                    index_count,
                    bind_group: Some(_),
                    instance_count,
                    ..
                } => *index_count > 0 && *instance_count > 0,
                CachedPlotGpu::Volume {
                    bind_group: Some(_),
                    ..
                } => true,
                _ => false,
            }
        })
    }

    /// Encode all visible scenes and plots into `color_view`, clearing depth per top-level block
    /// group and running WBOIT when transparent plots exist inside a group.
    pub fn encode_render_pass(
        &mut self,
        encoder: &mut wgpu::CommandEncoder,
        color_view: &wgpu::TextureView,
        graph: &SceneGraph,
        fb_width: u32,
        fb_height: u32,
        clear_bg: [f32; 4],
    ) {
        let Some((_, _, _, msaa_color_view)) = &self.msaa_color_tex else {
            return;
        };
        let Some((_, _, _, depth_view)) = &self.depth_tex else {
            return;
        };
        let oit_ready = self.oit_accum_tex.is_some()
            && self.oit_reveal_tex.is_some()
            && self.oit_composite_bg.is_some();
        let groups: Vec<(Vec<u64>, bool)> = graph
            .scene_render_groups()
            .into_iter()
            .filter_map(|group| {
                let has_opaque = group
                    .iter()
                    .any(|&sid| self.scene_draws_mode(graph, sid, fb_width, fb_height, RenderMode::Opaque));
                let has_oit = oit_ready
                    && group
                        .iter()
                        .any(|&sid| self.scene_draws_mode(graph, sid, fb_width, fb_height, RenderMode::Oit));
                (has_opaque || has_oit).then_some((group, has_oit))
            })
            .collect();
        if groups.is_empty() {
            let _rpass = encoder.begin_render_pass(&wgpu::RenderPassDescriptor {
                label: Some("wgpu_makie_clear_pass"),
                color_attachments: &[Some(wgpu::RenderPassColorAttachment {
                    view: color_view,
                    depth_slice: None,
                    resolve_target: None,
                    ops: wgpu::Operations {
                        load: wgpu::LoadOp::Clear(wgpu::Color {
                            r: clear_bg[0] as f64,
                            g: clear_bg[1] as f64,
                            b: clear_bg[2] as f64,
                            a: clear_bg[3] as f64,
                        }),
                        store: wgpu::StoreOp::Store,
                    },
                })],
                depth_stencil_attachment: None,
                ..Default::default()
            });
            return;
        }

        for (gi, (group, can_oit)) in groups.iter().enumerate() {
            let is_last_group = gi + 1 == groups.len();
            let can_oit = *can_oit;

            // Whether the opaque plots finish the picture, and whether they are drawn in two parts, as in `cull.rs`.
            let finishes = is_last_group && !can_oit;
            let in_two_parts = self.has_culled(graph, group, false);
            let culls = in_two_parts || (can_oit && self.has_culled(graph, group, true));

            // A graphics card that draws in tiles, such as Apple's, copies to memory only what a later pass reads.
            let keep = |read_later: bool| if read_later { wgpu::StoreOp::Store } else { wgpu::StoreOp::Discard };
            let color_load = if gi == 0 {
                wgpu::LoadOp::Clear(wgpu::Color {
                    r: clear_bg[0] as f64,
                    g: clear_bg[1] as f64,
                    b: clear_bg[2] as f64,
                    a: clear_bg[3] as f64,
                })
            } else {
                wgpu::LoadOp::Load
            };
            {
                let mut rpass = encoder.begin_render_pass(&wgpu::RenderPassDescriptor {
                    label: Some("wgpu_makie_color_pass"),
                    color_attachments: &[Some(wgpu::RenderPassColorAttachment {
                        view: msaa_color_view,
                        depth_slice: None,
                        resolve_target: if finishes && !in_two_parts { Some(color_view) } else { None },
                        ops: wgpu::Operations {
                            load: color_load,
                            store: keep(!finishes || in_two_parts),
                        },
                    })],
                    depth_stencil_attachment: Some(wgpu::RenderPassDepthStencilAttachment {
                        view: depth_view,
                        depth_ops: Some(wgpu::Operations {
                            load: wgpu::LoadOp::Clear(1.0),
                            store: keep(can_oit || culls),
                        }),
                        stencil_ops: None,
                    }),
                    ..Default::default()
                });

                self.draw_scene_list(&mut rpass, graph, group, fb_width, fb_height, RenderMode::Opaque);
            }
            if culls {
                self.encode_culling(encoder, graph, group);
            }
            if in_two_parts {
                let mut rpass = encoder.begin_render_pass(&wgpu::RenderPassDescriptor {
                    label: Some("wgpu_makie_missing_pieces_pass"),
                    color_attachments: &[Some(wgpu::RenderPassColorAttachment {
                        view: msaa_color_view,
                        depth_slice: None,
                        resolve_target: if finishes { Some(color_view) } else { None },
                        ops: wgpu::Operations { load: wgpu::LoadOp::Load, store: keep(!finishes) },
                    })],
                    depth_stencil_attachment: Some(wgpu::RenderPassDepthStencilAttachment {
                        view: depth_view,
                        depth_ops: Some(wgpu::Operations { load: wgpu::LoadOp::Load, store: keep(can_oit) }),
                        stencil_ops: None,
                    }),
                    ..Default::default()
                });
                self.draw_scene_list(&mut rpass, graph, group, fb_width, fb_height, RenderMode::MissingPieces);
            }

            if !can_oit {
                continue;
            }
            let (
                Some((_, _, _, accum_view)),
                Some((_, _, _, reveal_view)),
                Some(comp_bg),
            ) = (
                &self.oit_accum_tex,
                &self.oit_reveal_tex,
                &self.oit_composite_bg,
            ) else {
                continue;
            };
            {
                let mut rpass = encoder.begin_render_pass(&wgpu::RenderPassDescriptor {
                    label: Some("wgpu_makie_oit_pass"),
                    color_attachments: &[
                        Some(wgpu::RenderPassColorAttachment {
                            view: accum_view,
                            depth_slice: None,
                            resolve_target: None,
                            ops: wgpu::Operations {
                                load: wgpu::LoadOp::Clear(wgpu::Color::TRANSPARENT),
                                store: wgpu::StoreOp::Store,
                            },
                        }),
                        Some(wgpu::RenderPassColorAttachment {
                            view: reveal_view,
                            depth_slice: None,
                            resolve_target: None,
                            ops: wgpu::Operations {
                                load: wgpu::LoadOp::Clear(wgpu::Color::WHITE),
                                store: wgpu::StoreOp::Store,
                            },
                        }),
                    ],
                    depth_stencil_attachment: Some(wgpu::RenderPassDepthStencilAttachment {
                        view: depth_view,
                        depth_ops: Some(wgpu::Operations {
                            load: wgpu::LoadOp::Load,
                            store: wgpu::StoreOp::Discard,
                        }),
                        stencil_ops: None,
                    }),
                    ..Default::default()
                });
                self.draw_scene_list(&mut rpass, graph, group, fb_width, fb_height, RenderMode::Oit);
            }
            {
                let mut rpass = encoder.begin_render_pass(&wgpu::RenderPassDescriptor {
                    label: Some("wgpu_makie_oit_composite_pass"),
                    color_attachments: &[Some(wgpu::RenderPassColorAttachment {
                        view: msaa_color_view,
                        depth_slice: None,
                        resolve_target: if is_last_group { Some(color_view) } else { None },
                        ops: wgpu::Operations {
                            load: wgpu::LoadOp::Load,
                            store: keep(!is_last_group),
                        },
                    })],
                    depth_stencil_attachment: None,
                    ..Default::default()
                });
                rpass.set_viewport(0.0, 0.0, fb_width.max(1) as f32, fb_height.max(1) as f32, 0.0, 1.0);
                rpass.set_scissor_rect(0, 0, fb_width.max(1), fb_height.max(1));
                rpass.set_pipeline(&self.pipelines.oit_composite_pipeline);
                rpass.set_bind_group(0, comp_bg, &[]);
                rpass.draw(0..3, 0..1);
            }
        }
    }

    fn draw_scene_list<'a>(
        &'a self,
        rpass: &mut wgpu::RenderPass<'a>,
        graph: &'a SceneGraph,
        scene_ids: &[u64],
        fb_width: u32,
        fb_height: u32,
        mode: RenderMode,
    ) {
        for &sid in scene_ids {
            let Some(scene_node) = graph.scenes.get(&sid) else {
                continue;
            };
            let scene = &scene_node.state;
            if !scene.visible {
                continue;
            }
            let Some((vp, sc)) = self.scene_viewport_and_scissor(graph, scene, fb_width, fb_height)
            else {
                continue;
            };
            rpass.set_viewport(vp[0], vp[1], vp[2], vp[3], 0.0, 1.0);
            rpass.set_scissor_rect(sc[0], sc[1], sc[2], sc[3]);

            for &pid in &graph.plot_order {
                let entry = &graph.plots[&pid];
                if entry.payload.scene_id != sid || !entry.payload.visible {
                    continue;
                }
                match mode {
                    RenderMode::Opaque if entry.payload.transparency => continue,
                    RenderMode::MissingPieces if !self.culled.get(&pid).is_some_and(|culled| !culled.transparent()) => continue,
                    RenderMode::Oit if !entry.payload.transparency => continue,
                    RenderMode::Pick if !entry.payload.inspectable => continue,
                    _ => {}
                }
                let Some(rec) = self.cache.plots.get(&pid) else {
                    continue;
                };
                let uncut = matches!(mode, RenderMode::Opaque | RenderMode::MissingPieces) && entry.payload.clip_planes.is_empty();
                match &rec.gpu {
                    CachedPlotGpu::Lines {
                        bind_group: Some(bg),
                        uploaded_idx_count,
                        opaque,
                        ..
                    } => {
                        let is_seg = matches!(&entry.payload.primitive, PrimitiveKind::Lines(line) if line.is_segments);
                        let instances = segment_count(*uploaded_idx_count, is_seg);
                        if instances > 0 {
                            rpass.set_pipeline(if *opaque && matches!(mode, RenderMode::Opaque | RenderMode::MissingPieces) { &self.pipelines.opaque_lines } else { mode.select(&self.pipelines.lines) });
                            rpass.set_bind_group(0, bg, &[]);
                            self.draw_pieces(rpass, pid, mode, 0, 4, instances);
                        }
                    }
                    CachedPlotGpu::Sprites {
                        bind_group: Some(bg),
                        instance_count,
                        opaque,
                        ..
                    } if *instance_count > 0 => {
                        rpass.set_bind_group(0, bg, &[]);
                        rpass.set_pipeline(if *opaque && matches!(mode, RenderMode::Opaque | RenderMode::MissingPieces) {
                            &self.pipelines.opaque_sprites
                        } else {
                            mode.select(&self.pipelines.sprites)
                        });
                        self.draw_pieces(rpass, pid, mode, 0, 4, *instance_count);
                    }
                    CachedPlotGpu::Mesh {
                        vertex_buf,
                        index_buf,
                        index_count,
                        bind_group: Some(bg),
                        opaque,
                        ..
                    } if *index_count > 0 => {
                        rpass.set_pipeline(if *opaque && uncut { &self.pipelines.opaque_mesh } else { mode.select(&self.pipelines.mesh) });
                        rpass.set_bind_group(0, bg, &[]);
                        rpass.set_vertex_buffer(0, vertex_buf.slice(..));
                        rpass.set_index_buffer(index_buf.slice(..), wgpu::IndexFormat::Uint32);
                        rpass.draw_indexed(0..*index_count, 0, 0..1);
                    }
                    CachedPlotGpu::MeshScatter {
                        vertex_buf,
                        index_buf,
                        index_count,
                        bind_group: Some(bg),
                        instance_count,
                        opaque,
                        ..
                    } if *index_count > 0 && *instance_count > 0 => {
                        rpass.set_pipeline(if *opaque && uncut { &self.pipelines.opaque_meshscatter } else { mode.select(&self.pipelines.meshscatter) });
                        rpass.set_bind_group(0, bg, &[]);
                        rpass.set_vertex_buffer(0, vertex_buf.slice(..));
                        rpass.set_index_buffer(index_buf.slice(..), wgpu::IndexFormat::Uint32);
                        self.draw_pieces(rpass, pid, mode, 1, *index_count, *instance_count);
                    }
                    CachedPlotGpu::Volume {
                        bind_group: Some(bg),
                        ..
                    } => {
                        rpass.set_pipeline(mode.select(&self.pipelines.volume));
                        rpass.set_bind_group(0, bg, &[]);
                        rpass.draw(0..36, 0..1);
                    }
                    _ => {}
                }
            }
        }
    }

    /// Draw the pieces of a plot: all of them, or those on one of the lists that `cull.rs` makes. Each has
    /// `vertices` vertices, or indices if it is a mesh. The vertex buffer in `slot` tells the shader which piece it draws.
    fn draw_pieces(&self, rpass: &mut wgpu::RenderPass<'_>, pid: u64, mode: RenderMode, slot: u32, vertices: u32, count: u32) {
        let is_mesh = slot == 1;
        let missing = matches!(mode, RenderMode::MissingPieces | RenderMode::Oit);
        match self.culled.get(&pid).filter(|_| !matches!(mode, RenderMode::Pick)) {
            Some(culled) => {
                let (pieces, draws, at) = culled.list(missing);
                rpass.set_vertex_buffer(slot, pieces.slice(..));
                if is_mesh { rpass.draw_indexed_indirect(draws, at) } else { rpass.draw_indirect(draws, at) }
            }
            None => {
                rpass.set_vertex_buffer(slot, self.all_pieces.slice(..));
                if is_mesh { rpass.draw_indexed(0..vertices, 0, 0..count) } else { rpass.draw(0..vertices, 0..count) }
            }
        }
    }

    /// Render the scene offscreen and return top-down RGBA8 bytes (`width * height * 4`).
    pub fn render_to_rgba8(
        &mut self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        graph: &mut SceneGraph,
        width: u32,
        height: u32,
    ) -> Result<Vec<u8>, RenderError> {
        let w = width.max(1);
        let h = height.max(1);
        self.prepare(device, queue, graph, w, h);

        let tex = device.create_texture(&wgpu::TextureDescriptor {
            label: Some("offscreen_rgba8"),
            size: wgpu::Extent3d {
                width: w,
                height: h,
                depth_or_array_layers: 1,
            },
            mip_level_count: 1,
            sample_count: 1,
            dimension: wgpu::TextureDimension::D2,
            format: self.pipelines.color_format,
            usage: wgpu::TextureUsages::RENDER_ATTACHMENT | wgpu::TextureUsages::COPY_SRC,
            view_formats: &[],
        });
        let view = tex.create_view(&Default::default());
        let bg = root_clear_color(graph);

        let prev_offset = self.plot_offset_px;
        let prev_clip = self.plot_clip_rect_px;
        self.plot_offset_px = [0.0, 0.0];
        self.plot_clip_rect_px = None;
        let mut encoder = device.create_command_encoder(&Default::default());
        self.encode_render_pass(&mut encoder, &view, graph, w, h, bg);
        self.plot_offset_px = prev_offset;
        self.plot_clip_rect_px = prev_clip;

        let unpadded_bpr = w * 4;
        let align = wgpu::COPY_BYTES_PER_ROW_ALIGNMENT;
        let padded_bpr = unpadded_bpr.div_ceil(align) * align;
        let buf_size = (padded_bpr * h) as u64;

        let staging = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("offscreen_readback"),
            size: buf_size,
            usage: wgpu::BufferUsages::MAP_READ | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });
        encoder.copy_texture_to_buffer(
            tex.as_image_copy(),
            wgpu::TexelCopyBufferInfo {
                buffer: &staging,
                layout: wgpu::TexelCopyBufferLayout {
                    offset: 0,
                    bytes_per_row: Some(padded_bpr),
                    rows_per_image: Some(h),
                },
            },
            wgpu::Extent3d {
                width: w,
                height: h,
                depth_or_array_layers: 1,
            },
        );
        queue.submit(Some(encoder.finish()));

        let slice = staging.slice(..);
        let (tx, rx) = std::sync::mpsc::channel();
        slice.map_async(wgpu::MapMode::Read, move |res| {
            let _ = tx.send(res);
        });
        let _ = device.poll(wgpu::PollType::wait_indefinitely());
        rx.recv()
            .map_err(|_| RenderError::BufferMap)?
            .map_err(|_| RenderError::BufferMap)?;

        let mapped = slice
            .get_mapped_range()
            .map_err(|_| RenderError::BufferMap)?;
        let mut rgba = Vec::with_capacity((unpadded_bpr * h) as usize);
        let is_bgra = matches!(
            self.pipelines.color_format,
            wgpu::TextureFormat::Bgra8Unorm | wgpu::TextureFormat::Bgra8UnormSrgb
        );
        for row in 0..h {
            let start = (row * padded_bpr) as usize;
            let row_slice = &mapped[start..start + unpadded_bpr as usize];
            if is_bgra {
                for px in row_slice.chunks_exact(4) {
                    rgba.extend_from_slice(&[px[2], px[1], px[0], px[3]]);
                }
            } else {
                rgba.extend_from_slice(row_slice);
            }
        }
        drop(mapped);
        staging.unmap();
        Ok(rgba)
    }

    /// Execute GPU ID picking around `(x, y)` (Makie bottom-left unitless coordinates) within `range` pixels.
    pub fn pick_region(
        &mut self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        graph: &mut SceneGraph,
        fb_width: u32,
        fb_height: u32,
        x_unitless: i32,
        y_unitless: i32,
        range_unitless: i32,
    ) -> Result<Vec<(u64, u32)>, RenderError> {
        let w = fb_width.max(1);
        let h = fb_height.max(1);
        self.prepare(device, queue, graph, w, h);

        if self
            .pick_color_tex
            .as_ref()
            .is_none_or(|(pw, ph, _, _)| *pw != w || *ph != h)
        {
            let ctex = device.create_texture(&wgpu::TextureDescriptor {
                label: Some("pick_rg32u"),
                size: wgpu::Extent3d {
                    width: w,
                    height: h,
                    depth_or_array_layers: 1,
                },
                mip_level_count: 1,
                sample_count: 1,
                dimension: wgpu::TextureDimension::D2,
                format: wgpu::TextureFormat::Rg32Uint,
                usage: wgpu::TextureUsages::RENDER_ATTACHMENT | wgpu::TextureUsages::COPY_SRC,
                view_formats: &[],
            });
            let cview = ctex.create_view(&Default::default());
            let dtex = device.create_texture(&wgpu::TextureDescriptor {
                label: Some("pick_depth"),
                size: wgpu::Extent3d {
                    width: w,
                    height: h,
                    depth_or_array_layers: 1,
                },
                mip_level_count: 1,
                sample_count: 1,
                dimension: wgpu::TextureDimension::D2,
                format: wgpu::TextureFormat::Depth32Float,
                usage: wgpu::TextureUsages::RENDER_ATTACHMENT,
                view_formats: &[],
            });
            let dview = dtex.create_view(&Default::default());
            self.pick_color_tex = Some((w, h, ctex, cview));
            self.pick_depth_tex = Some((w, h, dtex, dview));
        }

        let (_, _, pick_tex, pick_view) = self.pick_color_tex.as_ref().unwrap();
        let (_, _, _, pick_depth_view) = self.pick_depth_tex.as_ref().unwrap();

        let mut encoder = device.create_command_encoder(&Default::default());
        let groups = graph.scene_render_groups();
        if groups.is_empty() {
            let _rpass = encoder.begin_render_pass(&wgpu::RenderPassDescriptor {
                label: Some("wgpu_makie_pick_clear_pass"),
                color_attachments: &[Some(wgpu::RenderPassColorAttachment {
                    view: pick_view,
                    depth_slice: None,
                    resolve_target: None,
                    ops: wgpu::Operations {
                        load: wgpu::LoadOp::Clear(wgpu::Color {
                            r: 0.0,
                            g: 0.0,
                            b: 0.0,
                            a: 0.0,
                        }),
                        store: wgpu::StoreOp::Store,
                    },
                })],
                depth_stencil_attachment: Some(wgpu::RenderPassDepthStencilAttachment {
                    view: pick_depth_view,
                    depth_ops: Some(wgpu::Operations {
                        load: wgpu::LoadOp::Clear(1.0),
                        store: wgpu::StoreOp::Store,
                    }),
                    stencil_ops: None,
                }),
                ..Default::default()
            });
        } else {
            for (gi, group) in groups.iter().enumerate() {
                let pick_load = if gi == 0 {
                    wgpu::LoadOp::Clear(wgpu::Color {
                        r: 0.0,
                        g: 0.0,
                        b: 0.0,
                        a: 0.0,
                    })
                } else {
                    wgpu::LoadOp::Load
                };
                let mut rpass = encoder.begin_render_pass(&wgpu::RenderPassDescriptor {
                    label: Some("wgpu_makie_pick_pass"),
                    color_attachments: &[Some(wgpu::RenderPassColorAttachment {
                        view: pick_view,
                        depth_slice: None,
                        resolve_target: None,
                        ops: wgpu::Operations {
                            load: pick_load,
                            store: wgpu::StoreOp::Store,
                        },
                    })],
                    depth_stencil_attachment: Some(wgpu::RenderPassDepthStencilAttachment {
                        view: pick_depth_view,
                        depth_ops: Some(wgpu::Operations {
                            load: wgpu::LoadOp::Clear(1.0),
                            store: wgpu::StoreOp::Store,
                        }),
                        stencil_ops: None,
                    }),
                    ..Default::default()
                });
                self.draw_scene_list(&mut rpass, graph, group, w, h, RenderMode::Pick);
            }
        }

        let ppu = graph.px_per_unit.max(0.5);
        let px_x = (self.plot_offset_px[0] + (x_unitless as f32) * ppu).round() as i32;
        let px_y_top = (h as i32) - 1 - ((self.plot_offset_px[1] + (y_unitless as f32) * ppu).round() as i32);
        let r = ((range_unitless.max(0) as f32) * ppu).ceil() as i32;
        let r2 = r * r;

        let x0 = (px_x - r).clamp(0, w as i32 - 1) as u32;
        let y0 = (px_y_top - r).clamp(0, h as i32 - 1) as u32;
        let x1 = (px_x + r).clamp(0, w as i32 - 1) as u32;
        let y1 = (px_y_top + r).clamp(0, h as i32 - 1) as u32;
        let rw = (x1 - x0 + 1).max(1);
        let rh = (y1 - y0 + 1).max(1);

        let unpadded_bpr = rw * 8; // Rg32Uint = 8 bytes per pixel
        let align = wgpu::COPY_BYTES_PER_ROW_ALIGNMENT;
        let padded_bpr = unpadded_bpr.div_ceil(align) * align;
        let staging = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("pick_readback"),
            size: (padded_bpr * rh) as u64,
            usage: wgpu::BufferUsages::MAP_READ | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });
        encoder.copy_texture_to_buffer(
            wgpu::TexelCopyTextureInfo {
                texture: pick_tex,
                mip_level: 0,
                origin: wgpu::Origin3d { x: x0, y: y0, z: 0 },
                aspect: wgpu::TextureAspect::All,
            },
            wgpu::TexelCopyBufferInfo {
                buffer: &staging,
                layout: wgpu::TexelCopyBufferLayout {
                    offset: 0,
                    bytes_per_row: Some(padded_bpr),
                    rows_per_image: Some(rh),
                },
            },
            wgpu::Extent3d {
                width: rw,
                height: rh,
                depth_or_array_layers: 1,
            },
        );
        queue.submit(Some(encoder.finish()));

        let slice = staging.slice(..);
        let (tx, rx) = std::sync::mpsc::channel();
        slice.map_async(wgpu::MapMode::Read, move |res| {
            let _ = tx.send(res);
        });
        let _ = device.poll(wgpu::PollType::wait_indefinitely());
        rx.recv()
            .map_err(|_| RenderError::BufferMap)?
            .map_err(|_| RenderError::BufferMap)?;

        let mapped = slice
            .get_mapped_range()
            .map_err(|_| RenderError::BufferMap)?;
        let mut best: HashMap<(u64, u32), i32> = HashMap::new();
        for row in 0..rh {
            let start = (row * padded_bpr) as usize;
            let bytes = &mapped[start..start + unpadded_bpr as usize];
            for col in 0..rw {
                let off = (col * 8) as usize;
                let obj_id = u32::from_le_bytes([
                    bytes[off],
                    bytes[off + 1],
                    bytes[off + 2],
                    bytes[off + 3],
                ]);
                let elem_idx = u32::from_le_bytes([
                    bytes[off + 4],
                    bytes[off + 5],
                    bytes[off + 6],
                    bytes[off + 7],
                ]);
                if obj_id == 0 {
                    continue;
                }
                let Some(&plot_id) = self.obj_to_id.get(obj_id as usize) else {
                    continue;
                };
                if plot_id == 0 {
                    continue;
                }
                let dx = (x0 + col) as i32 - px_x;
                let dy = (y0 + row) as i32 - px_y_top;
                let d2 = dx * dx + dy * dy;
                if d2 > r2 {
                    continue;
                }
                best.entry((plot_id, elem_idx))
                    .and_modify(|prev| {
                        if d2 < *prev {
                            *prev = d2;
                        }
                    })
                    .or_insert(d2);
            }
        }
        drop(mapped);
        staging.unmap();

        let mut hits: Vec<((u64, u32), i32)> = best.into_iter().collect();
        hits.sort_by_key(|(_, d2)| *d2);
        Ok(hits.into_iter().map(|(k, _)| k).collect())
    }
}

fn root_clear_color(graph: &SceneGraph) -> [f32; 4] {
    for &sid in &graph.scene_order {
        if let Some(s) = graph.scenes.get(&sid) {
            if s.state.parent.is_none() && s.state.clear {
                return s.state.background;
            }
        }
    }
    [1.0, 1.0, 1.0, 1.0]
}

/// Self-contained headless GPU renderer (no window system required).
pub struct HeadlessRenderer {
    pub device: wgpu::Device,
    pub queue: wgpu::Queue,
    pub renderer: WgpuRenderer,
}

impl HeadlessRenderer {
    pub fn new() -> Result<Self, RenderError> {
        let instance = wgpu::Instance::new(wgpu::InstanceDescriptor::new_without_display_handle());
        let adapter = pollster::block_on(instance.request_adapter(&wgpu::RequestAdapterOptions {
            power_preference: wgpu::PowerPreference::HighPerformance,
            compatible_surface: None,
            force_fallback_adapter: false,
            ..Default::default()
        }))
        .map_err(|_| RenderError::NoAdapter)?;

        let (device, queue) = pollster::block_on(adapter.request_device(&wgpu::DeviceDescriptor {
            label: Some("wgpu_makie_headless_device"),
            ..Default::default()
        }))
        .map_err(|e| RenderError::DeviceRequest(e.to_string()))?;

        let renderer = WgpuRenderer::new(&device, &queue, wgpu::TextureFormat::Rgba8Unorm);
        Ok(Self {
            device,
            queue,
            renderer,
        })
    }

    pub fn render_rgba8(
        &mut self,
        graph: &mut SceneGraph,
        width: u32,
        height: u32,
    ) -> Result<Vec<u8>, RenderError> {
        self.renderer
            .render_to_rgba8(&self.device, &self.queue, graph, width, height)
    }

    pub fn pick(
        &mut self,
        graph: &mut SceneGraph,
        width: u32,
        height: u32,
        x: i32,
        y: i32,
        range: i32,
    ) -> Result<Vec<(u64, u32)>, RenderError> {
        self.renderer
            .pick_region(&self.device, &self.queue, graph, width, height, x, y, range)
    }
}

/// Whether the color of each pixel depends only on how far it is from the line. The line can then
/// be drawn with fewer points. A style that uses the length or the direction of the line, or a
/// value of each point, needs every point.
fn only_shape_matters(line: &LinesData) -> bool {
    // Every field is listed, so that a new one has to be considered here.
    let LinesData {
        colors,
        linewidth,
        pattern,
        is_segments: _,
        positions: _,
        linecap: _,
        // The shader draws every join round. A miter join would depend on the direction of the line.
        joinstyle: _,
        miter_limit: _,
        pattern_length: _,
        colormap: _,
    } = line;
    // Where a transparent line crosses itself, its color depends on the number of segments.
    matches!(colors, ColorSource::Uniform { rgba } if rgba[3] >= 1.0)
        && matches!(linewidth, ScalarOrBuffer::Scalar1(_))
        && pattern.is_none()
}

fn try_stream_update_in_place(
    queue: &wgpu::Queue,
    rec: &mut GpuPlotRecord,
    entry: &PlotEntry,
) -> bool {
    match (&entry.payload.primitive, &mut rec.gpu) {
        // `update_one_plot` chooses and uploads the new points.
        (PrimitiveKind::Lines(d), CachedPlotGpu::Lines { .. })
            if matches!(d.colors, ColorSource::Uniform { .. })
                && matches!(d.linewidth, ScalarOrBuffer::Scalar1(_)) =>
        {
            rec.revision = entry.revision;
            true
        }
        (
            PrimitiveKind::Scatter(d),
            CachedPlotGpu::Sprites {
                pos_buf,
                raw_point_count,
                is_text: false,
                ..
            },
        ) if *raw_point_count > 0
            && matches!(d.colors, ColorSource::Uniform { .. })
            && matches!(d.quad_scale, ScalarOrBuffer::Scalar2(_))
            && matches!(d.quad_offset, ScalarOrBuffer::Scalar2(_))
            && matches!(d.marker_offset, ScalarOrBuffer::Scalar4(_) | ScalarOrBuffer::Scalar2(_))
            && matches!(d.rotation, ScalarOrBuffer::Scalar4(_))
            && matches!(d.sdf_uv, ScalarOrBuffer::Scalar4(_)) =>
        {
            let Ok(new_pos) = d.positions.as_f32() else {
                return false;
            };
            if new_pos.len() / 3 != *raw_point_count {
                return false;
            }
            let pos4 = pad_vec3_to_vec4(&new_pos);
            queue.write_buffer(pos_buf, 0, bytemuck::cast_slice(&pos4));
            rec.revision = entry.revision;
            true
        }
        _ => false,
    }
}

#[allow(clippy::too_many_arguments)]
fn update_one_plot(
    device: &wgpu::Device,
    queue: &wgpu::Queue,
    entry: &PlotEntry,
    scene: &wgpu_makie_proto::SceneState,
    obj_id: u32,
    px_per_unit: f32,
    atlas_size: u32,
    lines_bgl: &wgpu::BindGroupLayout,
    sprites_bgl: &wgpu::BindGroupLayout,
    mesh_bgl: &wgpu::BindGroupLayout,
    meshscatter_bgl: &wgpu::BindGroupLayout,
    volume_bgl: &wgpu::BindGroupLayout,
    linear_samp: &wgpu::Sampler,
    nearest_samp: &wgpu::Sampler,
    fallback_tex: &wgpu::TextureView,
    atlas_view: &wgpu::TextureView,
    gpu: &mut CachedPlotGpu,
) {
    let payload = &entry.payload;
    let billboard = match &payload.primitive {
        PrimitiveKind::Scatter(d) => d.billboard,
        _ => false,
    };
    let sm = space_matrices(scene, payload.space, payload.markerspace, billboard);
    let pv = sm.space_pv;
    let marker_pv = sm.marker_pv;
    let preproj = sm.preprojection;
    let res = [scene.viewport[2].max(1.0), scene.viewport[3].max(1.0)];
    let mut clips = [[0.0f32; 4]; 8];
    let n_clips = payload.clip_planes.len().min(8);
    clips[..n_clips].copy_from_slice(&payload.clip_planes[..n_clips]);

    match (&payload.primitive, gpu) {
        (
            PrimitiveKind::Lines(d),
            CachedPlotGpu::Lines {
                uniform_buf,
                pos_buf,
                col_rgba_buf,
                col_scalar_buf,
                width_buf,
                orig_idx_buf,
                cmap_tex,
                cmap_nearest,
                bind_group,
                uploaded_idx_count,
                chosen_for,
                pattern_buf,
                lengths_buf,
                lengths_for,
                ..
            },
        ) => {
            // Choose the points to draw again when the plot or its view changes.
            let to_clip = pv * Mat4::from_cols_array(&payload.model);
            let lod = entry.line_lod.as_ref().filter(|_| only_shape_matters(d));
            let view = lod.and_then(|_| LineView::new(&to_clip, res.map(|side| side * px_per_unit)));
            if *chosen_for != Some((entry.revision, view)) {
                let points = d.positions.as_f32().unwrap_or_default();
                let chosen = match (lod, &view) {
                    (Some(lod), Some(view)) => lod.select(view),
                    _ => (0..(points.len() / 3) as u32).collect(),
                };
                let pos4: Vec<[f32; 4]> = chosen
                    .iter()
                    .map(|&i| i as usize * 3)
                    .map(|i| [points[i], points[i + 1], points[i + 2], 1.0])
                    .collect();
                let usage = wgpu::BufferUsages::STORAGE;
                *pos_buf = create_buffer_with_data(device, "lines_pos", usage, bytemuck::cast_slice(&pos4));
                *orig_idx_buf = create_buffer_with_data(device, "lines_orig_idx", usage, bytemuck::cast_slice(&chosen));
                *uploaded_idx_count = chosen.len();
                *chosen_for = Some((entry.revision, view));
                *pattern_buf = match &d.pattern {
                    Some(samples) if !samples.is_empty() => {
                        create_buffer_with_data(device, "lines_pattern", usage, bytemuck::cast_slice(samples))
                    }
                    _ => create_dummy_storage(device, "lines_pattern"),
                };
                *bind_group = None;
            }
            let has_pattern = d.pattern.as_ref().is_some_and(|samples| !samples.is_empty());

            // The pattern of a dashed line follows the distance along the line on the screen, so
            // it changes with each zoom or pan. Each segment of `linesegments` starts the pattern
            // again, and needs no distances. A dashed line draws every point.
            let lengths_view = (to_clip.to_cols_array(), res.map(|side| side * px_per_unit));
            if has_pattern && !d.is_segments && *lengths_for != Some((entry.revision, lengths_view)) {
                let points = d.positions.as_f32().unwrap_or_default();
                let lengths = screen_lengths(&points, &to_clip, lengths_view.1);
                if !lengths.is_empty() {
                    let usage = wgpu::BufferUsages::STORAGE;
                    *lengths_buf = create_buffer_with_data(device, "lines_lengths", usage, bytemuck::cast_slice(&lengths));
                    *bind_group = None;
                }
                *lengths_for = Some((entry.revision, lengths_view));
            }

            let (color_mode, uniform_color) = color_mode_and_rgba(&d.colors);
            let (lowclip, highclip, nan_c, crange) = cmap_uniforms(d.colormap.as_ref());
            let (has_vw, uniform_lw) = match &d.linewidth {
                ScalarOrBuffer::Scalar1(w) => (0u32, *w),
                ScalarOrBuffer::Buffer { .. } => (1u32, 1.5),
                _ => (0u32, 1.5),
            };
            let u = LinesUniforms {
                proj_view: pv.to_cols_array(),
                model: payload.model,
                uniform_color,
                lowclip_color: lowclip,
                highclip_color: highclip,
                nan_color: nan_c,
                clip_planes: clips,
                resolution: res,
                colorrange: crange,
                px_per_unit,
                depth_shift: payload.depth_shift,
                uniform_linewidth: uniform_lw,
                is_segments: u32::from(d.is_segments),
                color_mode,
                cmap_nearest: u32::from(*cmap_nearest),
                has_vertex_width: has_vw,
                num_clip_planes: n_clips as u32,
                object_id: obj_id,
                pattern_len: d.pattern_length,
                linecap: d.linecap as u32,
                has_pattern: u32::from(has_pattern),
            };
            queue.write_buffer(uniform_buf, 0, bytemuck::bytes_of(&u));
            if bind_group.is_none() {
                let cm_view = cmap_tex
                    .as_ref()
                    .map(|(_, v)| v)
                    .unwrap_or(fallback_tex);
                let cm_samp = if *cmap_nearest {
                    nearest_samp
                } else {
                    linear_samp
                };
                *bind_group = Some(device.create_bind_group(&wgpu::BindGroupDescriptor {
                    label: Some("lines_bg"),
                    layout: lines_bgl,
                    entries: &[
                        wgpu::BindGroupEntry {
                            binding: 0,
                            resource: uniform_buf.as_entire_binding(),
                        },
                        wgpu::BindGroupEntry {
                            binding: 1,
                            resource: pos_buf.as_entire_binding(),
                        },
                        wgpu::BindGroupEntry {
                            binding: 2,
                            resource: col_rgba_buf.as_entire_binding(),
                        },
                        wgpu::BindGroupEntry {
                            binding: 3,
                            resource: col_scalar_buf.as_entire_binding(),
                        },
                        wgpu::BindGroupEntry {
                            binding: 4,
                            resource: width_buf.as_entire_binding(),
                        },
                        wgpu::BindGroupEntry {
                            binding: 5,
                            resource: orig_idx_buf.as_entire_binding(),
                        },
                        wgpu::BindGroupEntry {
                            binding: 6,
                            resource: wgpu::BindingResource::TextureView(cm_view),
                        },
                        wgpu::BindGroupEntry {
                            binding: 7,
                            resource: wgpu::BindingResource::Sampler(cm_samp),
                        },
                        wgpu::BindGroupEntry {
                            binding: 8,
                            resource: pattern_buf.as_entire_binding(),
                        },
                        wgpu::BindGroupEntry {
                            binding: 9,
                            resource: lengths_buf.as_entire_binding(),
                        },
                    ],
                }));
            }
        }
        (
            PrimitiveKind::Scatter(d),
            CachedPlotGpu::Sprites {
                uniform_buf,
                pos_buf,
                col_rgba_buf,
                col_scalar_buf,
                attrs_buf,
                cmap_tex,
                cmap_nearest,
                bind_group,
                ..
            },
        ) => {
            let (color_mode, uniform_color) = color_mode_and_rgba(&d.colors);
            let (stroke_color_mode, uniform_strokecolor) = color_mode_and_rgba(&d.strokecolor);
            let (lowclip, highclip, nan_c, crange) = cmap_uniforms(d.colormap.as_ref());
            let (has_qs, u_qs) = scalar2_info(&d.quad_scale);
            let (has_qo, u_qo) = scalar2_info(&d.quad_offset);
            let (has_mo, u_mo) = scalar4_info(&d.marker_offset, [0.0, 0.0, 0.0, 0.0]);
            let (has_rot, u_rot) = scalar4_info(&d.rotation, [0.0, 0.0, 0.0, 1.0]);
            let (has_suv, u_suv) = scalar4_info(&d.sdf_uv, [0.0, 0.0, 1.0, 1.0]);
            let u = SpritesUniforms {
                proj_view: marker_pv.to_cols_array(),
                preprojection: preproj.to_cols_array(),
                model: payload.model,
                uniform_color,
                uniform_strokecolor,
                glowcolor: d.glowcolor,
                lowclip_color: lowclip,
                highclip_color: highclip,
                nan_color: nan_c,
                clip_planes: clips,
                f32c_scale: d.f32c_scale,
                atlas_size: atlas_size as f32,
                resolution: res,
                colorrange: crange,
                uniform_quad_scale: u_qs,
                uniform_quad_offset: u_qo,
                uniform_marker_offset: u_mo,
                uniform_rotation: u_rot,
                uniform_sdf_uv: u_suv,
                px_per_unit,
                depth_shift: payload.depth_shift,
                strokewidth: d.strokewidth,
                glowwidth: d.glowwidth,
                sdf_shape: d.sdf_shape,
                billboard: u32::from(d.billboard),
                transform_marker: u32::from(d.transform_marker),
                color_mode,
                stroke_color_mode,
                has_quad_scale_buf: has_qs,
                has_quad_offset_buf: has_qo,
                has_marker_offset_buf: has_mo,
                has_rotation_buf: has_rot,
                has_sdf_uv_buf: has_suv,
                num_clip_planes: n_clips as u32,
                object_id: obj_id,
            };
            queue.write_buffer(uniform_buf, 0, bytemuck::bytes_of(&u));
            if bind_group.is_none() {
                let cm_view = cmap_tex
                    .as_ref()
                    .map(|(_, v)| v)
                    .unwrap_or(fallback_tex);
                let cm_samp = if *cmap_nearest {
                    nearest_samp
                } else {
                    linear_samp
                };
                *bind_group = Some(create_sprites_bg(
                    device,
                    sprites_bgl,
                    uniform_buf,
                    pos_buf,
                    col_rgba_buf,
                    col_scalar_buf,
                    attrs_buf,
                    atlas_view,
                    linear_samp,
                    cm_view,
                    cm_samp,
                ));
            }
        }
        (
            PrimitiveKind::Text(d),
            CachedPlotGpu::Sprites {
                uniform_buf,
                pos_buf,
                col_rgba_buf,
                col_scalar_buf,
                attrs_buf,
                cmap_tex,
                cmap_nearest,
                bind_group,
                ..
            },
        ) => {
            let (color_mode, uniform_color) = color_mode_and_rgba(&d.colors);
            let (stroke_color_mode, uniform_strokecolor) = color_mode_and_rgba(&d.strokecolor);
            let (lowclip, highclip, nan_c, crange) = cmap_uniforms(d.colormap.as_ref());
            let (has_qs, u_qs) = scalar2_info(&d.quad_scale);
            let (has_qo, u_qo) = scalar2_info(&d.quad_offset);
            let (has_mo, u_mo) = scalar4_info(&d.marker_offset, [0.0, 0.0, 0.0, 0.0]);
            let (has_rot, u_rot) = scalar4_info(&d.rotation, [0.0, 0.0, 0.0, 1.0]);
            let (has_suv, u_suv) = scalar4_info(&d.sdf_uv, [0.0, 0.0, 1.0, 1.0]);
            let u = SpritesUniforms {
                proj_view: marker_pv.to_cols_array(),
                preprojection: preproj.to_cols_array(),
                model: payload.model,
                uniform_color,
                uniform_strokecolor,
                glowcolor: d.glowcolor,
                lowclip_color: lowclip,
                highclip_color: highclip,
                nan_color: nan_c,
                clip_planes: clips,
                f32c_scale: d.f32c_scale,
                atlas_size: atlas_size as f32,
                resolution: res,
                colorrange: crange,
                uniform_quad_scale: u_qs,
                uniform_quad_offset: u_qo,
                uniform_marker_offset: u_mo,
                uniform_rotation: u_rot,
                uniform_sdf_uv: u_suv,
                px_per_unit,
                depth_shift: payload.depth_shift,
                strokewidth: d.strokewidth,
                glowwidth: d.glowwidth,
                sdf_shape: 3, // DISTANCEFIELD
                billboard: 0,
                transform_marker: u32::from(d.transform_marker),
                color_mode,
                stroke_color_mode,
                has_quad_scale_buf: has_qs,
                has_quad_offset_buf: has_qo,
                has_marker_offset_buf: has_mo,
                has_rotation_buf: has_rot,
                has_sdf_uv_buf: has_suv,
                num_clip_planes: n_clips as u32,
                object_id: obj_id,
            };
            queue.write_buffer(uniform_buf, 0, bytemuck::bytes_of(&u));
            if bind_group.is_none() {
                let cm_view = cmap_tex
                    .as_ref()
                    .map(|(_, v)| v)
                    .unwrap_or(fallback_tex);
                let cm_samp = if *cmap_nearest {
                    nearest_samp
                } else {
                    linear_samp
                };
                *bind_group = Some(create_sprites_bg(
                    device,
                    sprites_bgl,
                    uniform_buf,
                    pos_buf,
                    col_rgba_buf,
                    col_scalar_buf,
                    attrs_buf,
                    atlas_view,
                    linear_samp,
                    cm_view,
                    cm_samp,
                ));
            }
        }
        (
            PrimitiveKind::Mesh(d),
            CachedPlotGpu::Mesh {
                uniform_buf,
                color_tex,
                color_tex_nearest,
                cmap_tex,
                cmap_nearest,
                bind_group,
                pick_from_uv,
                ..
            },
        ) => {
            let (color_mode, uniform_color) = match &d.colors {
                ColorSource::Uniform { rgba } => (0, *rgba),
                ColorSource::PerVertexRgba { .. } => (1, [1.0; 4]),
                ColorSource::PerVertexScalar { .. } => (2, [1.0; 4]),
                ColorSource::Texture2D { format, .. } => match format {
                    wgpu_makie_proto::TextureFormatKind::Rgba8 => (3, [1.0; 4]),
                    wgpu_makie_proto::TextureFormatKind::R32f => (4, [1.0; 4]),
                },
            };
            let (lowclip, highclip, nan_c, crange) = cmap_uniforms(d.colormap.as_ref());
            let nm3 = Mat3::from_cols_array(&payload.world_normal_matrix);
            let nm4 = Mat4::from_mat3(nm3).to_cols_array();
            let uvt3 = Mat3::from_cols_array(&d.uv_transform);
            let uvt4 = Mat4::from_mat3(uvt3).to_cols_array();
            let lights = resolve_scene_lights(scene);
            let u = MeshUniforms {
                proj_view: pv.to_cols_array(),
                model: payload.model,
                world_normal_matrix: nm4,
                uv_transform: uvt4,
                uniform_color,
                lowclip_color: lowclip,
                highclip_color: highclip,
                nan_color: nan_c,
                clip_planes: clips,
                dir_light_dirs: lights.dir_dirs,
                dir_light_colors: lights.dir_colors,
                point_light_pos: lights.point_pos,
                point_light_colors: lights.point_colors,
                eyeposition: scene.camera.eyeposition,
                depth_shift: payload.depth_shift,
                ambient: scene.lights.ambient,
                shading: u32::from(d.shading),
                diffuse: d.diffuse,
                shininess: d.shininess,
                specular: d.specular,
                backlight: d.backlight,
                colorrange: crange,
                color_mode,
                interpolate_in_frag: u32::from(d.interpolate_in_fragment),
                num_clip_planes: n_clips as u32,
                object_id: obj_id,
                pick_from_uv: u32::from(*pick_from_uv),
                interpolate_tex: u32::from(!*color_tex_nearest),
                num_dir_lights: lights.num_dir,
                num_point_lights: lights.num_point,
                _pad0: [0, 0],
            };
            queue.write_buffer(uniform_buf, 0, bytemuck::bytes_of(&u));
            if bind_group.is_none() {
                let c_view = color_tex
                    .as_ref()
                    .map(|(_, v)| v)
                    .unwrap_or(fallback_tex);
                let cm_view = cmap_tex
                    .as_ref()
                    .map(|(_, v)| v)
                    .unwrap_or(fallback_tex);
                let cm_samp = if *cmap_nearest {
                    nearest_samp
                } else {
                    linear_samp
                };
                *bind_group = Some(device.create_bind_group(&wgpu::BindGroupDescriptor {
                    label: Some("mesh_bg"),
                    layout: mesh_bgl,
                    entries: &[
                        wgpu::BindGroupEntry {
                            binding: 0,
                            resource: uniform_buf.as_entire_binding(),
                        },
                        wgpu::BindGroupEntry {
                            binding: 1,
                            resource: wgpu::BindingResource::TextureView(c_view),
                        },
                        wgpu::BindGroupEntry {
                            binding: 2,
                            resource: wgpu::BindingResource::Sampler(nearest_samp),
                        },
                        wgpu::BindGroupEntry {
                            binding: 3,
                            resource: wgpu::BindingResource::TextureView(cm_view),
                        },
                        wgpu::BindGroupEntry {
                            binding: 4,
                            resource: wgpu::BindingResource::Sampler(cm_samp),
                        },
                    ],
                }));
            }
        }
        (
            PrimitiveKind::Voxels(d),
            CachedPlotGpu::Mesh {
                uniform_buf,
                color_tex,
                color_tex_nearest,
                cmap_tex,
                cmap_nearest,
                bind_group,
                pick_from_uv,
                ..
            },
        ) => {
            let nm3 = Mat3::from_cols_array(&payload.world_normal_matrix);
            let nm4 = Mat4::from_mat3(nm3).to_cols_array();
            let uvt4 = Mat4::IDENTITY.to_cols_array();
            let lights = resolve_scene_lights(scene);
            let u = MeshUniforms {
                proj_view: pv.to_cols_array(),
                model: payload.model,
                world_normal_matrix: nm4,
                uv_transform: uvt4,
                uniform_color: [1.0; 4],
                lowclip_color: [0.0; 4],
                highclip_color: [0.0; 4],
                nan_color: [0.0; 4],
                clip_planes: clips,
                dir_light_dirs: lights.dir_dirs,
                dir_light_colors: lights.dir_colors,
                point_light_pos: lights.point_pos,
                point_light_colors: lights.point_colors,
                eyeposition: scene.camera.eyeposition,
                depth_shift: payload.depth_shift,
                ambient: scene.lights.ambient,
                shading: u32::from(d.shading),
                diffuse: d.diffuse,
                shininess: d.shininess,
                specular: d.specular,
                backlight: d.backlight,
                colorrange: [0.0, 1.0],
                color_mode: 1, // PerVertexRgba baked per face corner
                interpolate_in_frag: 0,
                num_clip_planes: n_clips as u32,
                object_id: obj_id,
                pick_from_uv: u32::from(*pick_from_uv),
                interpolate_tex: u32::from(!*color_tex_nearest),
                num_dir_lights: lights.num_dir,
                num_point_lights: lights.num_point,
                _pad0: [0, 0],
            };
            queue.write_buffer(uniform_buf, 0, bytemuck::bytes_of(&u));
            if bind_group.is_none() {
                let c_view = color_tex
                    .as_ref()
                    .map(|(_, v)| v)
                    .unwrap_or(fallback_tex);
                let cm_view = cmap_tex
                    .as_ref()
                    .map(|(_, v)| v)
                    .unwrap_or(fallback_tex);
                let cm_samp = if *cmap_nearest {
                    nearest_samp
                } else {
                    linear_samp
                };
                *bind_group = Some(device.create_bind_group(&wgpu::BindGroupDescriptor {
                    label: Some("voxels_mesh_bg"),
                    layout: mesh_bgl,
                    entries: &[
                        wgpu::BindGroupEntry {
                            binding: 0,
                            resource: uniform_buf.as_entire_binding(),
                        },
                        wgpu::BindGroupEntry {
                            binding: 1,
                            resource: wgpu::BindingResource::TextureView(c_view),
                        },
                        wgpu::BindGroupEntry {
                            binding: 2,
                            resource: wgpu::BindingResource::Sampler(nearest_samp),
                        },
                        wgpu::BindGroupEntry {
                            binding: 3,
                            resource: wgpu::BindingResource::TextureView(cm_view),
                        },
                        wgpu::BindGroupEntry {
                            binding: 4,
                            resource: wgpu::BindingResource::Sampler(cm_samp),
                        },
                    ],
                }));
            }
        }
        (
            PrimitiveKind::Volume(d),
            CachedPlotGpu::Volume {
                uniform_buf,
                vol_tex: (_, vol_view),
                cmap_tex,
                cmap_nearest,
                bind_group,
            },
        ) => {
            let (lowclip, highclip, nan_c, crange) = cmap_uniforms(Some(&d.colormap));
            let lights = resolve_scene_lights(scene);
            let inv_model = Mat4::from_cols_array(&payload.model).inverse().to_cols_array();
            let u = VolumeUniforms {
                proj_view: pv.to_cols_array(),
                model: payload.model,
                inv_model,
                lowclip_color: lowclip,
                highclip_color: highclip,
                nan_color: nan_c,
                clip_planes: clips,
                dir_light_dirs: lights.dir_dirs,
                dir_light_colors: lights.dir_colors,
                point_light_pos: lights.point_pos,
                point_light_colors: lights.point_colors,
                bounds_min: d.bounds_min,
                isovalue: d.isovalue,
                bounds_max: d.bounds_max,
                isorange: d.isorange,
                eyeposition: scene.camera.eyeposition,
                absorption: d.absorption,
                ambient: scene.lights.ambient,
                shading: u32::from(d.shading),
                diffuse: d.diffuse,
                shininess: d.shininess,
                specular: d.specular,
                backlight: d.backlight,
                dims: d.dims,
                algorithm: d.algorithm,
                colorrange: crange,
                samples: d.samples.clamp(16, 512),
                num_clip_planes: n_clips as u32,
                num_dir_lights: lights.num_dir,
                num_point_lights: lights.num_point,
                object_id: obj_id,
                depth_shift: payload.depth_shift,
            };
            queue.write_buffer(uniform_buf, 0, bytemuck::bytes_of(&u));
            if bind_group.is_none() {
                let cm_view = cmap_tex
                    .as_ref()
                    .map(|(_, v)| v)
                    .unwrap_or(fallback_tex);
                let cm_samp = if *cmap_nearest {
                    nearest_samp
                } else {
                    linear_samp
                };
                *bind_group = Some(device.create_bind_group(&wgpu::BindGroupDescriptor {
                    label: Some("volume_bg"),
                    layout: volume_bgl,
                    entries: &[
                        wgpu::BindGroupEntry {
                            binding: 0,
                            resource: uniform_buf.as_entire_binding(),
                        },
                        wgpu::BindGroupEntry {
                            binding: 1,
                            resource: wgpu::BindingResource::TextureView(vol_view),
                        },
                        wgpu::BindGroupEntry {
                            binding: 2,
                            resource: wgpu::BindingResource::TextureView(cm_view),
                        },
                        wgpu::BindGroupEntry {
                            binding: 3,
                            resource: wgpu::BindingResource::Sampler(cm_samp),
                        },
                    ],
                }));
            }
        }
        (
            PrimitiveKind::MeshScatter(d),
            CachedPlotGpu::MeshScatter {
                uniform_buf,
                inst_pos_buf,
                inst_scale_buf,
                inst_rot_buf,
                col_rgba_buf,
                col_scalar_buf,
                cmap_tex,
                cmap_nearest,
                bind_group,
                ..
            },
        ) => {
            let (color_mode, uniform_color) = color_mode_and_rgba(&d.colors);
            let (lowclip, highclip, nan_c, crange) = cmap_uniforms(d.colormap.as_ref());
            let (has_sc, u_sc4) = scalar4_info(&d.instance_scales, [1.0, 1.0, 1.0, 1.0]);
            let (has_rot, u_rot) = scalar4_info(&d.instance_rotations, [0.0, 0.0, 0.0, 1.0]);
            let lights = resolve_scene_lights(scene);
            let u = MeshScatterUniforms {
                proj_view: pv.to_cols_array(),
                model: payload.model,
                uniform_color,
                lowclip_color: lowclip,
                highclip_color: highclip,
                nan_color: nan_c,
                clip_planes: clips,
                dir_light_dirs: lights.dir_dirs,
                dir_light_colors: lights.dir_colors,
                point_light_pos: lights.point_pos,
                point_light_colors: lights.point_colors,
                eyeposition: scene.camera.eyeposition,
                depth_shift: payload.depth_shift,
                ambient: scene.lights.ambient,
                shading: u32::from(d.shading),
                diffuse: d.diffuse,
                shininess: d.shininess,
                specular: d.specular,
                backlight: d.backlight,
                f32c_scale: d.f32c_scale,
                transform_marker: u32::from(d.transform_marker),
                uniform_scale: [u_sc4[0], u_sc4[1], u_sc4[2]],
                has_scale_buf: has_sc,
                uniform_rotation: u_rot,
                colorrange: crange,
                color_mode,
                has_rot_buf: has_rot,
                num_clip_planes: n_clips as u32,
                object_id: obj_id,
                num_dir_lights: lights.num_dir,
                num_point_lights: lights.num_point,
            };
            queue.write_buffer(uniform_buf, 0, bytemuck::bytes_of(&u));
            if bind_group.is_none() {
                let cm_view = cmap_tex
                    .as_ref()
                    .map(|(_, v)| v)
                    .unwrap_or(fallback_tex);
                let cm_samp = if *cmap_nearest {
                    nearest_samp
                } else {
                    linear_samp
                };
                *bind_group = Some(device.create_bind_group(&wgpu::BindGroupDescriptor {
                    label: Some("ms_bg"),
                    layout: meshscatter_bgl,
                    entries: &[
                        wgpu::BindGroupEntry {
                            binding: 0,
                            resource: uniform_buf.as_entire_binding(),
                        },
                        wgpu::BindGroupEntry {
                            binding: 1,
                            resource: inst_pos_buf.as_entire_binding(),
                        },
                        wgpu::BindGroupEntry {
                            binding: 2,
                            resource: inst_scale_buf.as_entire_binding(),
                        },
                        wgpu::BindGroupEntry {
                            binding: 3,
                            resource: inst_rot_buf.as_entire_binding(),
                        },
                        wgpu::BindGroupEntry {
                            binding: 4,
                            resource: col_rgba_buf.as_entire_binding(),
                        },
                        wgpu::BindGroupEntry {
                            binding: 5,
                            resource: col_scalar_buf.as_entire_binding(),
                        },
                        wgpu::BindGroupEntry {
                            binding: 6,
                            resource: wgpu::BindingResource::TextureView(cm_view),
                        },
                        wgpu::BindGroupEntry {
                            binding: 7,
                            resource: wgpu::BindingResource::Sampler(cm_samp),
                        },
                    ],
                }));
            }
        }
        _ => {}
    }
}

fn color_mode_and_rgba(src: &ColorSource) -> (u32, [f32; 4]) {
    match src {
        ColorSource::Uniform { rgba } => (0, *rgba),
        ColorSource::PerVertexRgba { .. } => (1, [1.0; 4]),
        ColorSource::PerVertexScalar { .. } => (2, [1.0; 4]),
        ColorSource::Texture2D { .. } => (0, [1.0; 4]),
    }
}

fn cmap_uniforms(cm: Option<&wgpu_makie_proto::ColormapData>) -> ([f32; 4], [f32; 4], [f32; 4], [f32; 2]) {
    if let Some(c) = cm {
        (c.lowclip, c.highclip, c.nan_color, c.range)
    } else {
        ([0.0; 4], [0.0; 4], [0.0; 4], [0.0, 1.0])
    }
}

fn scalar2_info(sob: &ScalarOrBuffer) -> (u32, [f32; 2]) {
    match sob {
        ScalarOrBuffer::Scalar1(v) => (0, [*v, *v]),
        ScalarOrBuffer::Scalar2(v) => (0, *v),
        ScalarOrBuffer::Buffer { .. } => (1, [1.0, 1.0]),
        _ => (0, [1.0, 1.0]),
    }
}

fn scalar4_info(sob: &ScalarOrBuffer, default: [f32; 4]) -> (u32, [f32; 4]) {
    match sob {
        ScalarOrBuffer::Scalar1(v) => (0, [*v, *v, *v, 1.0]),
        ScalarOrBuffer::Scalar2(v) => (0, [v[0], v[1], 0.0, 1.0]),
        ScalarOrBuffer::Scalar3(v) => (0, [v[0], v[1], v[2], 1.0]),
        ScalarOrBuffer::Scalar4(v) => (0, *v),
        ScalarOrBuffer::Buffer { .. } => (1, default),
    }
}

#[allow(clippy::too_many_arguments)]
fn create_sprites_bg(
    device: &wgpu::Device,
    layout: &wgpu::BindGroupLayout,
    uniform_buf: &wgpu::Buffer,
    pos_buf: &wgpu::Buffer,
    col_rgba_buf: &wgpu::Buffer,
    col_scalar_buf: &wgpu::Buffer,
    attrs_buf: &wgpu::Buffer,
    atlas_view: &wgpu::TextureView,
    atlas_samp: &wgpu::Sampler,
    cmap_view: &wgpu::TextureView,
    cmap_samp: &wgpu::Sampler,
) -> wgpu::BindGroup {
    device.create_bind_group(&wgpu::BindGroupDescriptor {
        label: Some("sprites_bg"),
        layout,
        entries: &[
            wgpu::BindGroupEntry { binding: 0, resource: uniform_buf.as_entire_binding() },
            wgpu::BindGroupEntry { binding: 1, resource: pos_buf.as_entire_binding() },
            wgpu::BindGroupEntry { binding: 2, resource: col_rgba_buf.as_entire_binding() },
            wgpu::BindGroupEntry { binding: 3, resource: col_scalar_buf.as_entire_binding() },
            wgpu::BindGroupEntry { binding: 4, resource: attrs_buf.as_entire_binding() },
            wgpu::BindGroupEntry { binding: 6, resource: wgpu::BindingResource::TextureView(atlas_view) },
            wgpu::BindGroupEntry { binding: 7, resource: wgpu::BindingResource::Sampler(atlas_samp) },
            wgpu::BindGroupEntry { binding: 8, resource: wgpu::BindingResource::TextureView(cmap_view) },
            wgpu::BindGroupEntry { binding: 9, resource: wgpu::BindingResource::Sampler(cmap_samp) },
        ],
    })
}

fn bgl_uniform(binding: u32) -> wgpu::BindGroupLayoutEntry {
    wgpu::BindGroupLayoutEntry {
        binding,
        visibility: wgpu::ShaderStages::VERTEX | wgpu::ShaderStages::FRAGMENT | wgpu::ShaderStages::COMPUTE,
        ty: wgpu::BindingType::Buffer {
            ty: wgpu::BufferBindingType::Uniform,
            has_dynamic_offset: false,
            min_binding_size: None,
        },
        count: None,
    }
}

fn bgl_storage(binding: u32) -> wgpu::BindGroupLayoutEntry {
    wgpu::BindGroupLayoutEntry {
        binding,
        visibility: wgpu::ShaderStages::VERTEX,
        ty: wgpu::BindingType::Buffer {
            ty: wgpu::BufferBindingType::Storage { read_only: true },
            has_dynamic_offset: false,
            min_binding_size: None,
        },
        count: None,
    }
}

/// A buffer that the vertex shader reads, and also `piece_bounds` of the compute shader `cull.wgsl`.
fn bgl_storage_culled(binding: u32) -> wgpu::BindGroupLayoutEntry {
    wgpu::BindGroupLayoutEntry { visibility: wgpu::ShaderStages::VERTEX | wgpu::ShaderStages::COMPUTE, ..bgl_storage(binding) }
}

#[derive(Clone, Copy)]
enum RenderMode {
    Opaque,
    /// The pieces of opaque plots that `cull.rs` finds missing in the picture.
    MissingPieces,
    Oit,
    Pick,
}

impl RenderMode {
    fn select<'a>(self, pair: &'a PipelinePair) -> &'a wgpu::RenderPipeline {
        match self {
            RenderMode::Opaque | RenderMode::MissingPieces => &pair.color,
            RenderMode::Oit => &pair.oit,
            RenderMode::Pick => &pair.pick,
        }
    }
}

fn bgl_tex3d(binding: u32, filterable: bool) -> wgpu::BindGroupLayoutEntry {
    wgpu::BindGroupLayoutEntry {
        binding,
        visibility: wgpu::ShaderStages::FRAGMENT,
        ty: wgpu::BindingType::Texture {
            sample_type: wgpu::TextureSampleType::Float { filterable },
            view_dimension: wgpu::TextureViewDimension::D3,
            multisampled: false,
        },
        count: None,
    }
}

fn bgl_tex2d(binding: u32, filterable: bool) -> wgpu::BindGroupLayoutEntry {
    wgpu::BindGroupLayoutEntry {
        binding,
        visibility: wgpu::ShaderStages::VERTEX | wgpu::ShaderStages::FRAGMENT,
        ty: wgpu::BindingType::Texture {
            sample_type: wgpu::TextureSampleType::Float { filterable },
            view_dimension: wgpu::TextureViewDimension::D2,
            multisampled: false,
        },
        count: None,
    }
}

fn bgl_tex2d_ms(binding: u32) -> wgpu::BindGroupLayoutEntry {
    wgpu::BindGroupLayoutEntry {
        binding,
        visibility: wgpu::ShaderStages::FRAGMENT,
        ty: wgpu::BindingType::Texture {
            sample_type: wgpu::TextureSampleType::Float { filterable: false },
            view_dimension: wgpu::TextureViewDimension::D2,
            multisampled: true,
        },
        count: None,
    }
}

fn bgl_sampler(binding: u32, filtering: bool) -> wgpu::BindGroupLayoutEntry {
    wgpu::BindGroupLayoutEntry {
        binding,
        visibility: wgpu::ShaderStages::VERTEX | wgpu::ShaderStages::FRAGMENT,
        ty: wgpu::BindingType::Sampler(if filtering {
            wgpu::SamplerBindingType::Filtering
        } else {
            wgpu::SamplerBindingType::NonFiltering
        }),
        count: None,
    }
}

fn build_pair(
    device: &wgpu::Device,
    label: &str,
    wgsl: &str,
    bgl: wgpu::BindGroupLayout,
    color_format: wgpu::TextureFormat,
    vertex_layouts: &[Option<wgpu::VertexBufferLayout<'_>>],
    topology: wgpu::PrimitiveTopology,
    cull_mode: Option<wgpu::Face>,
) -> PipelinePair {
    let shader = device.create_shader_module(wgpu::ShaderModuleDescriptor {
        label: Some(label),
        source: wgpu::ShaderSource::Wgsl(wgsl.into()),
    });
    let pl_layout = device.create_pipeline_layout(&wgpu::PipelineLayoutDescriptor {
        label: Some(label),
        bind_group_layouts: &[Some(&bgl)],
        immediate_size: 0,
    });
    let depth_state = Some(wgpu::DepthStencilState {
        format: wgpu::TextureFormat::Depth32Float,
        depth_write_enabled: Some(true),
        depth_compare: Some(wgpu::CompareFunction::LessEqual),
        stencil: wgpu::StencilState::default(),
        bias: wgpu::DepthBiasState::default(),
    });
    let oit_depth_state = Some(wgpu::DepthStencilState {
        format: wgpu::TextureFormat::Depth32Float,
        depth_write_enabled: Some(false),
        depth_compare: Some(wgpu::CompareFunction::LessEqual),
        stencil: wgpu::StencilState::default(),
        bias: wgpu::DepthBiasState::default(),
    });
    let prim_state = wgpu::PrimitiveState {
        topology,
        front_face: wgpu::FrontFace::Ccw,
        cull_mode,
        ..Default::default()
    };
    let msaa_state = wgpu::MultisampleState {
        count: MSAA_SAMPLES,
        mask: !0,
        alpha_to_coverage_enabled: false,
    };
    let color = device.create_render_pipeline(&wgpu::RenderPipelineDescriptor {
        label: Some(&format!("{label}_color")),
        layout: Some(&pl_layout),
        vertex: wgpu::VertexState {
            module: &shader,
            entry_point: Some("vs_main"),
            buffers: vertex_layouts,
            compilation_options: Default::default(),
        },
        fragment: Some(wgpu::FragmentState {
            module: &shader,
            entry_point: Some("fs_main"),
            targets: &[Some(wgpu::ColorTargetState {
                format: color_format,
                blend: Some(wgpu::BlendState::ALPHA_BLENDING),
                write_mask: wgpu::ColorWrites::ALL,
            })],
            compilation_options: Default::default(),
        }),
        primitive: prim_state,
        depth_stencil: depth_state.clone(),
        multisample: msaa_state,
        multiview_mask: None,
        cache: None,
    });

    let oit = device.create_render_pipeline(&wgpu::RenderPipelineDescriptor {
        label: Some(&format!("{label}_oit")),
        layout: Some(&pl_layout),
        vertex: wgpu::VertexState {
            module: &shader,
            entry_point: Some("vs_main"),
            buffers: vertex_layouts,
            compilation_options: Default::default(),
        },
        fragment: Some(wgpu::FragmentState {
            module: &shader,
            entry_point: Some("fs_oit"),
            targets: &[
                Some(wgpu::ColorTargetState {
                    format: wgpu::TextureFormat::Rgba16Float,
                    blend: Some(wgpu::BlendState {
                        color: wgpu::BlendComponent {
                            src_factor: wgpu::BlendFactor::One,
                            dst_factor: wgpu::BlendFactor::One,
                            operation: wgpu::BlendOperation::Add,
                        },
                        alpha: wgpu::BlendComponent {
                            src_factor: wgpu::BlendFactor::One,
                            dst_factor: wgpu::BlendFactor::One,
                            operation: wgpu::BlendOperation::Add,
                        },
                    }),
                    write_mask: wgpu::ColorWrites::ALL,
                }),
                Some(wgpu::ColorTargetState {
                    format: wgpu::TextureFormat::Rgba8Unorm,
                    blend: Some(wgpu::BlendState {
                        color: wgpu::BlendComponent {
                            src_factor: wgpu::BlendFactor::Zero,
                            dst_factor: wgpu::BlendFactor::OneMinusSrc,
                            operation: wgpu::BlendOperation::Add,
                        },
                        alpha: wgpu::BlendComponent {
                            src_factor: wgpu::BlendFactor::Zero,
                            dst_factor: wgpu::BlendFactor::OneMinusSrcAlpha,
                            operation: wgpu::BlendOperation::Add,
                        },
                    }),
                    write_mask: wgpu::ColorWrites::ALL,
                }),
            ],
            compilation_options: Default::default(),
        }),
        primitive: prim_state,
        depth_stencil: oit_depth_state,
        multisample: msaa_state,
        multiview_mask: None,
        cache: None,
    });

    let pick = device.create_render_pipeline(&wgpu::RenderPipelineDescriptor {
        label: Some(&format!("{label}_pick")),
        layout: Some(&pl_layout),
        vertex: wgpu::VertexState {
            module: &shader,
            entry_point: Some("vs_main"),
            buffers: vertex_layouts,
            compilation_options: Default::default(),
        },
        fragment: Some(wgpu::FragmentState {
            module: &shader,
            entry_point: Some("fs_pick"),
            targets: &[Some(wgpu::ColorTargetState {
                format: wgpu::TextureFormat::Rg32Uint,
                blend: None,
                write_mask: wgpu::ColorWrites::ALL,
            })],
            compilation_options: Default::default(),
        }),
        primitive: prim_state,
        depth_stencil: depth_state,
        multisample: wgpu::MultisampleState::default(),
        multiview_mask: None,
        cache: None,
    });

    PipelinePair { color, oit, pick, bgl }
}

fn create_lines_pipelines(device: &wgpu::Device, color_format: wgpu::TextureFormat) -> PipelinePair {
    let bgl = device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
        label: Some("lines_bgl"),
        entries: &[
            bgl_uniform(0),
            bgl_storage_culled(1),
            bgl_storage(2),
            bgl_storage(3),
            bgl_storage_culled(4),
            bgl_storage_culled(5),
            bgl_tex2d(6, true),
            bgl_sampler(7, true),
            // The fragment shader reads the pattern.
            wgpu::BindGroupLayoutEntry {
                visibility: wgpu::ShaderStages::FRAGMENT,
                ..bgl_storage(8)
            },
            bgl_storage(9),
        ],
    });
    build_pair(
        device,
        "lines",
        LINES_WGSL,
        bgl,
        color_format,
        &[Some(piece_layout(&PIECE_AT_0))],
        wgpu::PrimitiveTopology::TriangleStrip,
        None,
    )
}

fn create_sprites_pipelines(device: &wgpu::Device, color_format: wgpu::TextureFormat) -> PipelinePair {
    let bgl = device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
        label: Some("sprites_bgl"),
        entries: &[
            bgl_uniform(0),
            bgl_storage_culled(1),
            bgl_storage(2),
            bgl_storage(3),
            bgl_storage_culled(4),
            bgl_tex2d(6, true),
            bgl_sampler(7, true),
            bgl_tex2d(8, true),
            bgl_sampler(9, true),
        ],
    });
    build_pair(
        device,
        "sprites",
        SPRITES_WGSL,
        bgl,
        color_format,
        &[Some(piece_layout(&PIECE_AT_0))],
        wgpu::PrimitiveTopology::TriangleStrip,
        None,
    )
}

/// The pipeline for opaque plots. Nothing is blended, so the parts of a plot may be drawn in any order. For
/// markers and lines, the shader says which samples of a pixel they cover.
fn create_opaque_pipeline(
    device: &wgpu::Device,
    label: &str,
    wgsl: &str,
    bgl: &wgpu::BindGroupLayout,
    color_format: wgpu::TextureFormat,
    vertex_layouts: &[Option<wgpu::VertexBufferLayout<'_>>],
    topology: wgpu::PrimitiveTopology,
) -> wgpu::RenderPipeline {
    let shader = device.create_shader_module(wgpu::ShaderModuleDescriptor {
        label: Some(label),
        source: wgpu::ShaderSource::Wgsl(wgsl.into()),
    });
    let layout = device.create_pipeline_layout(&wgpu::PipelineLayoutDescriptor {
        label: Some(label),
        bind_group_layouts: &[Some(bgl)],
        immediate_size: 0,
    });
    device.create_render_pipeline(&wgpu::RenderPipelineDescriptor {
        label: Some(label),
        layout: Some(&layout),
        vertex: wgpu::VertexState { module: &shader, entry_point: Some("vs_main"), buffers: vertex_layouts, compilation_options: Default::default() },
        fragment: Some(wgpu::FragmentState {
            module: &shader,
            entry_point: Some("fs_opaque"),
            targets: &[Some(wgpu::ColorTargetState { format: color_format, blend: None, write_mask: wgpu::ColorWrites::ALL })],
            compilation_options: Default::default(),
        }),
        primitive: wgpu::PrimitiveState { topology, ..Default::default() },
        depth_stencil: Some(wgpu::DepthStencilState {
            format: wgpu::TextureFormat::Depth32Float,
            depth_write_enabled: Some(true),
            depth_compare: Some(wgpu::CompareFunction::LessEqual),
            stencil: Default::default(),
            bias: Default::default(),
        }),
        multisample: wgpu::MultisampleState { count: MSAA_SAMPLES, ..Default::default() },
        multiview_mask: None,
        cache: None,
    })
}

/// The vertex buffer that tells a shader which piece of a plot it draws, as one number for each instance.
fn piece_layout(attribute: &[wgpu::VertexAttribute; 1]) -> wgpu::VertexBufferLayout<'_> {
    wgpu::VertexBufferLayout { array_stride: 4, step_mode: wgpu::VertexStepMode::Instance, attributes: attribute }
}
const PIECE_AT_0: [wgpu::VertexAttribute; 1] = wgpu::vertex_attr_array![0 => Uint32];
const PIECE_AT_3: [wgpu::VertexAttribute; 1] = wgpu::vertex_attr_array![3 => Uint32];

fn create_all_pieces(device: &wgpu::Device, count: u32) -> wgpu::Buffer {
    let all: Vec<u32> = (0..count).collect();
    create_buffer_with_data(device, "all_pieces", wgpu::BufferUsages::VERTEX, bytemuck::cast_slice(&all))
}

/// The number of segments of a line with `points` points, or of separate segments with two points each.
fn segment_count(points: usize, separate: bool) -> u32 {
    (if separate { points / 2 } else { points.saturating_sub(1) }) as u32
}

fn mesh_vertex_layout() -> wgpu::VertexBufferLayout<'static> {
    const ATTRIBUTES: [wgpu::VertexAttribute; 5] = wgpu::vertex_attr_array![0 => Float32x3, 1 => Float32x3, 2 => Float32x2, 3 => Float32x4, 4 => Float32];
    wgpu::VertexBufferLayout {
        array_stride: std::mem::size_of::<MeshVertex>() as u64,
        step_mode: wgpu::VertexStepMode::Vertex,
        attributes: &ATTRIBUTES,
    }
}

fn create_mesh_pipelines(device: &wgpu::Device, color_format: wgpu::TextureFormat) -> PipelinePair {
    let bgl = device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
        label: Some("mesh_bgl"),
        entries: &[
            bgl_uniform(0),
            bgl_tex2d(1, false),
            bgl_sampler(2, false),
            bgl_tex2d(3, true),
            bgl_sampler(4, true),
        ],
    });
    build_pair(
        device,
        "mesh",
        MESH_WGSL,
        bgl,
        color_format,
        &[Some(mesh_vertex_layout())],
        wgpu::PrimitiveTopology::TriangleList,
        None,
    )
}

fn meshscatter_vertex_layout() -> wgpu::VertexBufferLayout<'static> {
    const ATTRIBUTES: [wgpu::VertexAttribute; 3] = wgpu::vertex_attr_array![0 => Float32x3, 1 => Float32x3, 2 => Float32x2];
    wgpu::VertexBufferLayout {
        array_stride: std::mem::size_of::<MeshScatterVertex>() as u64,
        step_mode: wgpu::VertexStepMode::Vertex,
        attributes: &ATTRIBUTES,
    }
}

fn create_meshscatter_pipelines(
    device: &wgpu::Device,
    color_format: wgpu::TextureFormat,
) -> PipelinePair {
    let bgl = device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
        label: Some("meshscatter_bgl"),
        entries: &[
            bgl_uniform(0),
            bgl_storage_culled(1),
            bgl_storage_culled(2),
            bgl_storage_culled(3),
            bgl_storage(4),
            bgl_storage(5),
            bgl_tex2d(6, true),
            bgl_sampler(7, true),
        ],
    });
    build_pair(
        device,
        "meshscatter",
        MESHSCATTER_WGSL,
        bgl,
        color_format,
        &[Some(meshscatter_vertex_layout()), Some(piece_layout(&PIECE_AT_3))],
        wgpu::PrimitiveTopology::TriangleList,
        None,
    )
}

fn create_volume_pipelines(
    device: &wgpu::Device,
    color_format: wgpu::TextureFormat,
) -> PipelinePair {
    let bgl = device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
        label: Some("volume_bgl"),
        entries: &[
            bgl_uniform(0),
            bgl_tex3d(1, false),
            bgl_tex2d(2, true),
            bgl_sampler(3, true),
        ],
    });
    build_pair(
        device,
        "volume",
        include_str!("shaders/volume.wgsl"),
        bgl,
        color_format,
        &[],
        wgpu::PrimitiveTopology::TriangleList,
        Some(wgpu::Face::Front),
    )
}

fn create_oit_composite_pipeline(
    device: &wgpu::Device,
    color_format: wgpu::TextureFormat,
) -> (wgpu::RenderPipeline, wgpu::BindGroupLayout) {
    let bgl = device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
        label: Some("oit_composite_bgl"),
        entries: &[bgl_tex2d_ms(0), bgl_tex2d_ms(1)],
    });
    let shader = device.create_shader_module(wgpu::ShaderModuleDescriptor {
        label: Some("oit_composite"),
        source: wgpu::ShaderSource::Wgsl(include_str!("shaders/oit_composite.wgsl").into()),
    });
    let pl_layout = device.create_pipeline_layout(&wgpu::PipelineLayoutDescriptor {
        label: Some("oit_composite"),
        bind_group_layouts: &[Some(&bgl)],
        immediate_size: 0,
    });
    let pipeline = device.create_render_pipeline(&wgpu::RenderPipelineDescriptor {
        label: Some("oit_composite_pipeline"),
        layout: Some(&pl_layout),
        vertex: wgpu::VertexState {
            module: &shader,
            entry_point: Some("vs_main"),
            buffers: &[],
            compilation_options: Default::default(),
        },
        fragment: Some(wgpu::FragmentState {
            module: &shader,
            entry_point: Some("fs_main"),
            targets: &[Some(wgpu::ColorTargetState {
                format: color_format,
                blend: Some(wgpu::BlendState::ALPHA_BLENDING),
                write_mask: wgpu::ColorWrites::ALL,
            })],
            compilation_options: Default::default(),
        }),
        primitive: wgpu::PrimitiveState::default(),
        depth_stencil: None,
        multisample: wgpu::MultisampleState {
            count: MSAA_SAMPLES,
            mask: !0,
            alpha_to_coverage_enabled: false,
        },
        multiview_mask: None,
        cache: None,
    });
    (pipeline, bgl)
}
