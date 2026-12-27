use crate::{BAND, Error, Instance, MAX_TRIANGLES, Scene, Surface, math::*};
use crate::{Coverage, Light, ShadowMap, blend::Blends, gloss};
use std::mem::size_of;

pub(crate) const NEAR: u8 = 16;
pub(crate) const OUTSIDE: u8 = 63;
pub(crate) const WIDE: u8 = 64;
pub(crate) const INVALID: u8 = 128;

fn project_instance(view: Matrix, instance: Matrix) -> Matrix {
    instance.map(|p| {
        std::array::from_fn(|i| {
            let xy = view[1][i].mul_add(p[1], view[0][i] * p[0]);
            let xyz = view[2][i].mul_add(p[2], xy);
            view[3][i].mul_add(p[3], xyz)
        })
    })
}

#[derive(Default, Clone, Copy)]
pub(crate) struct DiffuseVertex {
    pub normal: [f32; 3],
    pub color: [f32; 4],
}

impl From<&Projected> for DiffuseVertex {
    fn from(v: &Projected) -> Self {
        Self { normal: v.normal, color: v.color }
    }
}

#[derive(Default, Clone, Copy)]
pub(crate) struct Projected {
    pub clip: [f32; 4],
    pub world: [f32; 3],
    pub normal: [f32; 3],
    pub color: [f32; 4],
    pub uv: [f32; 2],
    pub screen: [f32; 4],
    pub code: u8,
    pub local: [f32; 3],
    pub local_normal: [f32; 3],
    pub card: u32,
}

impl Projected {
    #[inline]
    fn classify(&mut self, half: [f32; 2]) {
        let finite = |v: [f32; 3]| v[0].is_finite() & v[1].is_finite() & v[2].is_finite();
        if !(finite(self.world) & finite(self.normal)) {
            self.code = INVALID;
            return;
        }
        self.classify_clip(half);
    }

    #[inline]
    fn classify_clip(&mut self, half: [f32; 2]) {
        let [x, y, z, w] = self.clip;
        if !(x.is_finite() & y.is_finite() & z.is_finite() & w.is_finite()) {
            self.code = INVALID;
            return;
        }
        if (x.abs() <= w) & (y.abs() <= w) & (z >= 0.) & (z <= w) {
            self.project(half);
            return;
        }
        self.code = u8::from(x < -w)
            | u8::from(x > w) << 1
            | u8::from(y < -w) << 2
            | u8::from(y > w) << 3
            | u8::from(z < 0.) << 4
            | u8::from(z > w) << 5
            | u8::from(x.abs() > 8. * w || y.abs() > 8. * w) << 6;
        if self.code & (NEAR | WIDE) == 0 {
            self.project(half)
        }
    }

    #[inline]
    fn project(&mut self, half: [f32; 2]) {
        let [x, y, z, w] = self.clip;
        let inv = 1. / w;
        if w <= 0. || !inv.is_finite() {
            self.code = INVALID;
            return;
        }
        self.screen = [
            ((x * inv + 1.) * half[0] * 256.).round() / 256.,
            ((1. - y * inv) * half[1] * 256.).round() / 256.,
            z * inv,
            inv,
        ];
        if !(self.screen[0].is_finite() & self.screen[1].is_finite() & self.screen[2].is_finite()) {
            self.code = INVALID;
        }
    }

    fn mixed(self, other: Self, t: f32) -> Self {
        Self {
            clip: mix(self.clip, other.clip, t),
            world: mix(self.world, other.world, t),
            normal: mix(self.normal, other.normal, t),
            color: mix(self.color, other.color, t),
            uv: mix(self.uv, other.uv, t),
            local: mix(self.local, other.local, t),
            local_normal: mix(self.local_normal, other.local_normal, t),
            card: self.card,
            ..Self::default()
        }
    }
}

#[derive(Clone, Copy)]
enum Side {
    Left,
    Right,
    Open,
    Closed,
}

#[derive(Clone, Copy)]
pub(crate) struct Edge {
    start: f64,
    slope: f64,
    side: Side,
}

impl Edge {
    pub(crate) fn new(a: [f64; 2], b: [f64; 2]) -> Self {
        let dx = a[1] - b[1];
        let dy = b[0] - a[0];
        let offset = b[1] * a[0] - b[0] * a[1];
        if dx == 0. {
            Self { start: offset, slope: dy, side: if dy > 0. { Side::Closed } else { Side::Open } }
        } else {
            Self { start: -offset / dx, slope: -dy / dx, side: if dx > 0. { Side::Left } else { Side::Right } }
        }
    }
    fn ordered(mut e: [Self; 3]) -> [Self; 3] {
        if !matches!(e[0].side, Side::Left) {
            let index = if matches!(e[1].side, Side::Left) { 1 } else { 2 };
            e.swap(0, index);
        }
        if !matches!(e[1].side, Side::Right) {
            e.swap(1, 2);
        }
        e
    }

    #[inline]
    pub fn crossings(self, y: [f64; 4], offsets: [f64; 4]) -> [f64; 4] {
        std::array::from_fn(|i| self.start + self.slope * y[i] - offsets[i])
    }

    #[inline]
    pub fn narrow(self, y: [f64; 4], offset: [f64; 4], left: &mut [f64; 4], right: &mut [f64; 4]) {
        let line = y.map(|sy| self.start + self.slope * sy);
        match self.side {
            Side::Left => {
                for s in 0..4 {
                    let x = line[s] - offset[s];
                    if x > left[s] {
                        left[s] = x
                    }
                }
            }
            Side::Right => {
                for s in 0..4 {
                    let x = line[s] - offset[s];
                    if x < right[s] {
                        right[s] = x
                    }
                }
            }
            Side::Open => {
                for s in 0..4 {
                    if line[s] <= 0. {
                        right[s] = 0.;
                    }
                }
            }
            Side::Closed => {
                for s in 0..4 {
                    if line[s] < 0. {
                        right[s] = 0.;
                    }
                }
            }
        }
    }
    #[inline]
    pub(crate) fn clip(self, y: f64, x_offset: f64, left: &mut f64, right: &mut f64) {
        let value = self.start + self.slope * y;
        match self.side {
            Side::Left => *left = left.max(value - x_offset),
            Side::Right => *right = right.min(value - x_offset),
            Side::Open if value <= 0. => *right = f64::NEG_INFINITY,
            Side::Closed if value < 0. => *right = f64::NEG_INFINITY,
            _ => {}
        }
    }
}

pub(crate) struct Triangle {
    pub vertices: [u32; 3],
    pub surface: u32,
    pub face: Face,
    pub turned: bool,
    pub fog_base: Option<[f32; 3]>,
    pub weight: [f32; 3],
    pub weight_x: [f32; 3],
    pub weight_y: [f32; 3],
}

pub(crate) struct Face {
    pub even: Option<u32>,
    pub min_x: usize,
    pub max_x: usize,
    pub min_y: usize,
    pub max_y: usize,
    pub edges: [Edge; 3],
    pub depth: [f32; 3],
}

impl std::ops::Deref for Triangle {
    type Target = Face;
    fn deref(&self) -> &Face {
        &self.face
    }
}

impl Triangle {
    #[inline]
    pub fn corners<'a>(&self, frame: &'a Frame) -> [&'a Projected; 3] {
        self.vertices.map(|v| &frame.vertices[v as usize])
    }
    #[inline]
    pub fn weight_at(&self, x: usize, y: usize) -> [f32; 3] {
        self.weights((x - self.min_x) as f32, (y - self.min_y) as f32)
    }
    #[inline(always)]
    pub fn weights(&self, dx: f32, dy: f32) -> [f32; 3] {
        std::array::from_fn(|i| self.weight[i] + self.weight_x[i] * dx + self.weight_y[i] * dy)
    }
}

#[derive(Default)]
struct GeometryCache {
    view: Matrix,
    limit: usize,
    shapes: Vec<Shape>,
}

struct Shape {
    mesh: std::sync::Weak<crate::MeshData>,
    transform: Matrix,
    color: u32,
}

impl Shape {
    fn matches(&self, object: &Instance, previous: &Surface) -> bool {
        let surface = &object.surface;
        self.mesh.as_ptr() == std::sync::Arc::as_ptr(&object.mesh.0)
            && self.transform == object.transform
            && self.color == object.color
            && surface.culls == previous.culls
            && surface.flips_back == previous.flips_back
    }
}

#[derive(Default)]
pub(crate) struct Frame {
    pub width: usize,
    pub height: usize,
    pub clear: u32,
    pub eye: [f32; 3],
    pub light: Light,
    pub linear: bool,
    pub diffuse_only: bool,
    pub shadow: ShadowMap,
    pub lanes: usize,
    pub first_blend: usize,
    pub front: Option<bool>,
    pub blends: Blends,
    pub cards: crate::cards::Cards,
    pub panels: Vec<crate::panel::Paint>,
    pub emissions: Vec<crate::emitter::Emission>,
    pub first_panel: usize,
    pub first_emission: usize,
    pub ascii: bool,
    pub vertices: Vec<Projected>,
    pub diffuse: Vec<DiffuseVertex>,
    pub casters: Vec<[f32; 3]>,
    pub triangles: Vec<Triangle>,
    pub shader_ids: Vec<u32>,
    pub faces: Vec<Face>,
    pub layers: crate::layers::Layers,
    pub(super) flat_color: Option<u32>,
    discarded: usize,
    pub surfaces: Vec<Surface>,
    pub samples: Vec<Option<crate::shader::Samples>>,
    pub bands: Vec<Vec<u32>>,
    references: usize,
    cache: GeometryCache,
    pub flat: bool,
    pub animates_clouds: bool,
    half: [f32; 2],
    polygon: Vec<Projected>,
    clipped: Vec<Projected>,
}

fn flat_color(object: &Instance) -> Option<u32> {
    let rgb = |color: u32| xyz(color.to_le_bytes().map(|v| v as f32 / 255.));
    object.mesh.0.flat_color.map(|color| pack(mul(rgb(color), rgb(object.color))))
}

impl Frame {
    pub fn bytes(&self) -> usize {
        (self.vertices.capacity() + self.polygon.capacity() + self.clipped.capacity()) * size_of::<Projected>()
            + self.cache.shapes.capacity() * size_of::<Shape>()
            + self.diffuse.capacity() * size_of::<DiffuseVertex>()
            + self.casters.capacity() * 12
            + self.cards.bytes()
            + self.sample_bytes()
            + self.panels.capacity() * size_of::<crate::panel::Paint>()
            + self.emissions.capacity() * size_of::<crate::emitter::Emission>()
            + self.blends.bytes()
            + self.shadow.bytes()
            + self.light.bytes()
            + self.layers.bytes()
            + self.faces.capacity() * size_of::<Face>()
            + self.triangles.capacity() * size_of::<Triangle>()
            + self.shader_ids.capacity() * size_of::<u32>()
            + self.surfaces.capacity() * size_of::<Surface>()
            + self.bands.capacity() * size_of::<Vec<u32>>()
            + self.bands.iter().map(|b| b.capacity() * 4).sum::<usize>()
    }

    pub fn receives_sun(&self, scene: &Scene) -> bool {
        let sun = self.light.towards_sun;
        if self.light.sun == [0.; 3] {
            return false;
        }
        if sun[1] > 0. && !self.cards.cards.is_empty() {
            return true;
        }
        self.triangles[..self.first_emission].iter().enumerate().any(|(i, t)| {
            let s = if i < self.first_panel {
                &self.surfaces[t.surface as usize]
            } else {
                &self.panels[t.surface as usize].surface
            };
            if s.kind == 0 || (s.kind == 2 && s.metalness >= 1.) {
                return false;
            }
            let driven = s.glyph.and_then(|i| scene.detail.glyphs.get(i)).is_some_and(|g| g.live.light > 0.);
            t.corners(self).iter().any(|v| {
                let facing = dot(v.normal, sun);
                if t.turned { facing < 0. || facing > 0. && driven } else { facing > 0. }
            })
        })
    }

    pub fn drop_sources(&mut self) {
        self.panels.clear();
        self.emissions.clear();
        self.blends.clear();
        if self.cache.shapes.is_empty()
            || self.surfaces.iter().any(|s| {
                s.texture.is_some()
                    || s.normal_map.is_some()
                    || s.finish_map.is_some()
                    || s.emission_texture.is_some()
                    || s.linear.is_some()
            })
        {
            self.surfaces.clear();
            self.cache.shapes.clear();
        }
    }

    pub fn prepare(&mut self, scene: &Scene, width: usize, height: usize) -> Result<bool, Error> {
        let clear = self.clear;
        match self.setup(scene, width, height) {
            Ok(reused) => Ok(reused && self.clear == clear),
            Err(error) => {
                self.cache.shapes.clear();
                self.animates_clouds = false;
                Err(error)
            }
        }
    }

    fn setup(&mut self, scene: &Scene, width: usize, height: usize) -> Result<bool, Error> {
        let view = &scene.view;
        let eligible = !scene.instances.is_empty()
            && view.light.projection.is_none()
            && !view.linear
            && scene.detail.panels.is_empty()
            && scene.detail.emitters.is_empty()
            && scene.instances.len() <= 20_000
            && scene.instances.iter().all(|i| {
                i.mesh.0.model.is_none()
                    && i.surface.shader.is_none()
                    && i.surface.shader_range.is_none()
                    && i.surface.glyph.is_none()
                    && i.surface.coverage == Coverage::Opaque
                    && !i.mesh.indices().is_empty()
            });
        let plain = |s: &Surface| {
            s.kind == 0
                && s.texture.is_none()
                && s.normal_map.is_none()
                && s.finish_map.is_none()
                && s.emission == [0.; 3]
        };
        self.diffuse_only = !view.linear
            && !view.ascii
            && !view.light.fogs()
            && view.light.projection.is_none()
            && scene.detail.panels.is_empty()
            && scene.detail.emitters.is_empty()
            && scene.instances.iter().all(|i| {
                let s = &i.surface;
                s.kind <= 1
                    && s.shader.is_none()
                    && s.glyph.is_none()
                    && s.coverage == Coverage::Opaque
                    && s.texture.is_none()
                    && s.normal_map.is_none()
                    && s.finish_map.is_none()
                    && s.emission == [0.; 3]
                    && view.light.is_uniform(s, None)
            });
        self.cards.prepare(&scene.detail, view, width, height)?;
        let compact = eligible
            && !view.ascii
            && !view.light.fogs()
            && self.cards.cards.is_empty()
            && scene.instances.iter().all(|i| {
                i.mesh.0.flat_color.is_some()
                    && plain(&i.surface)
                    && i.transform.iter().flatten().all(|c| c.abs() <= 1e12)
            });
        let reuse = eligible
            && self.flat_color.is_some() == compact
            && self.width == width
            && self.height == height
            && self.ascii == view.ascii
            && self.cache.view == view.view_proj
            && self.cache.limit == view.triangles
            && self.cache.shapes.len() == scene.instances.len()
            && self
                .cache
                .shapes
                .iter()
                .zip(&scene.instances)
                .zip(&self.surfaces)
                .all(|((shape, object), surface)| shape.matches(object, surface));
        let fog_change = self.light.fogs() != view.light.fogs();
        if !reuse {
            self.cache.shapes.clear();
        }
        self.width = width;
        self.height = height;
        self.half = [width as f32 * 0.5, height as f32 * 0.5];
        self.eye = view.eye;
        self.linear = view.linear;
        self.light.prepare(&view.light);
        if let Some(projection) = self.light.projection {
            self.shadow.restart(projection, self.lanes)?
        } else {
            self.shadow = ShadowMap::default()
        }
        self.blends.clear();
        self.first_blend = usize::MAX;
        self.front = None;
        self.ascii = view.ascii;
        let [r, g, b, a] = view.background.to_le_bytes();
        let premultiply = |c: u8| ((c as u32 * a as u32 + 127) / 255) as u8;
        self.clear =
            u32::from_le_bytes([premultiply(r), premultiply(g), premultiply(b), if self.ascii { 255 } else { a }]);
        if reuse {
            let mut repaint = fog_change;
            for (object, old) in scene.instances.iter().zip(&mut self.surfaces) {
                repaint |= !plain(old) || !plain(&object.surface);
                old.clone_from(&object.surface);
            }
            if repaint {
                self.flat = true;
                for i in 0..self.triangles.len() {
                    let t = &self.triangles[i];
                    let surface = &self.surfaces[t.surface as usize];
                    let flat = self.uniform(surface, t.corners(self), t.turned);
                    let t = &mut self.triangles[i];
                    (t.face.even, t.fog_base) = match flat {
                        Some(c) if self.light.fogs() => (None, Some(c)),
                        Some(c) => (Some(pack(c)), None),
                        None => (None, None),
                    };
                    self.flat &= t.even.is_some();
                }
            }
            return Ok(compact);
        }
        self.flat = true;
        self.flat_color = None;
        self.faces.clear();
        self.discarded = 0;
        self.diffuse.clear();
        let diffuse_models = self.diffuse_only
            && view.light.clouds.is_none()
            && self.cards.cards.is_empty()
            && scene.instances.len() > 1
            && scene.instances.iter().all(|i| i.mesh.0.model.is_some() && i.surface.shader_range.is_none());
        self.vertices.clear();
        self.triangles.clear();
        self.shader_ids.clear();
        self.surfaces.clear();
        self.bands.resize_with(height.div_ceil(BAND), Vec::new);
        for band in &mut self.bands {
            band.clear();
        }
        self.references = 0;

        let mut budget = view.triangles.min(MAX_TRIANGLES);
        if scene.instances.len() > 20_000 {
            return Err(Error::Limit);
        }
        self.layers.clear();
        if compact && self.prepare_layers(scene, budget) {
            self.surfaces.extend(scene.instances.iter().map(|i| i.surface.clone()));
        } else {
            self.layers.clear();
            for object in &scene.instances {
                let indices = object.mesh.indices();
                let count = indices.len() / 3;
                if count == 0 || count > budget {
                    continue;
                }
                budget -= count;
                self.casters.clear();
                let base = if compact {
                    self.place_flat(object, view.view_proj)?;
                    0
                } else if !self.linear
                    && let Some(bindings) = &object.mesh.0.model
                {
                    self.place_model(object, bindings, view)?
                } else {
                    self.place(object, view.view_proj)?
                };
                self.add_surface(object, base, &scene.detail)?;
                if compact {
                    self.discarded += self.vertices.len();
                } else if diffuse_models {
                    self.diffuse.try_reserve(self.vertices.len()).map_err(|_| Error::Limit)?;
                    self.diffuse.extend(self.vertices.iter().map(DiffuseVertex::from));
                    self.discarded = self.diffuse.len();
                    self.vertices.clear();
                }
            }
        }
        if compact {
            self.vertices.clear();
        }
        self.add_blended(&scene.detail)?;
        if self.linear {
            for surface in &mut self.surfaces {
                if surface.linear.is_none() {
                    surface.linear = Some(gloss::Gloss::plain(surface));
                }
            }
        }
        self.prepare_shaders();
        self.first_panel = self.triangles.len();
        self.add_panels(scene)?;
        self.first_emission = self.triangles.len();
        self.add_emitters(scene)?;
        self.shadow.settle()?;
        if eligible && self.surfaces.len() == scene.instances.len() {
            self.cache.view = view.view_proj;
            self.cache.limit = view.triangles;
            self.cache.shapes.extend(scene.instances.iter().map(|i| Shape {
                mesh: std::sync::Arc::downgrade(&i.mesh.0),
                transform: i.transform,
                color: i.color,
            }));
        }
        Ok(false)
    }

    fn prepare_layers(&mut self, scene: &Scene, budget: usize) -> bool {
        if !self.layers.begin(scene, budget, self.bands.len()) {
            return false;
        }
        for object in &scene.instances {
            self.flat_color = flat_color(object);
            let whole = project_instance(scene.view.view_proj, object.transform);
            if !self.layers.add(object, whole, self.flat_color.unwrap_or(self.clear), self.half) {
                return false;
            }
        }
        self.layers.finish(&mut self.bands)
    }

    fn place_flat(&mut self, object: &Instance, projection: Matrix) -> Result<(), Error> {
        let vertices = object.mesh.vertices();
        if self.discarded + vertices.len() > MAX_TRIANGLES * 3 {
            return Err(Error::Limit);
        }
        self.flat_color = flat_color(object);
        let whole = project_instance(projection, object.transform);
        if self.vertices.len() < vertices.len() {
            self.vertices.try_reserve(vertices.len() - self.vertices.len()).map_err(|_| Error::Limit)?;
        }
        self.vertices.resize(vertices.len(), Projected::default());
        for (v, p) in vertices.iter().zip(&mut self.vertices) {
            let [x, y, z] = v.position;
            p.clip = transform(whole, [x, y, z, 1.]);
            p.code = 0;
            p.classify_clip(self.half);
        }
        Ok(())
    }

    fn place(&mut self, object: &Instance, projection: Matrix) -> Result<u32, Error> {
        let m = object.transform;
        let whole = project_instance(projection, m);
        let tint = if self.linear {
            gloss::decode(object.color.to_le_bytes())
        } else {
            object.color.to_le_bytes().map(|c| c as f32 / 255.)
        };
        let turn = std::array::from_fn(|i| {
            let v = xyz(m[i]);
            let length = dot(v, v).max(1e-8);
            v.map(|x| x / length)
        });
        let base = self.vertices.len();
        let vertices = object.mesh.vertices();
        let size = if object.surface.shader.is_some() {
            [1.; 3]
        } else if object.surface.glyph.is_some() {
            std::array::from_fn(|i| dot(xyz(m[i]), xyz(m[i])).sqrt())
        } else {
            [0.; 3]
        };
        if self.discarded + base + vertices.len() > MAX_TRIANGLES * 3 {
            return Err(Error::Limit);
        }
        self.vertices.try_reserve(vertices.len()).map_err(|_| Error::Limit)?;
        for v in vertices {
            let [x, y, z] = v.position;
            let at = [x, y, z, 1.];
            let mut color = if self.linear && object.mesh.0.model.is_some() {
                [1.; 4]
            } else if self.linear {
                gloss::decode(v.color.to_le_bytes())
            } else {
                v.color.to_le_bytes().map(|c| c as f32 / 255.)
            };
            let alpha = color[3];
            color = mul(color, tint);
            if !self.linear && object.surface.coverage == Coverage::Opaque {
                color[3] = alpha
            }
            self.push_vertex(Projected {
                clip: transform(whole, at),
                world: xyz(transform(m, at)),
                normal: interpolate(turn, v.normal),
                color,
                uv: v.uv,
                local: mul(v.position, size),
                local_normal: v.normal,
                ..Default::default()
            })?;
        }
        Ok(base as u32)
    }

    #[inline]
    pub fn push_vertex(&mut self, mut v: Projected) -> Result<u32, Error> {
        let id = self.vertices.len();
        if id >= MAX_TRIANGLES * 3 {
            return Err(Error::Limit);
        }
        v.classify(self.half);
        self.vertices.push(v);
        Ok(id as u32)
    }

    pub fn submit(&mut self, ids: [u32; 3], index: u32, surface: &Surface) -> Result<(), Error> {
        self.submit_source(ids, index, surface, 0)
    }

    pub fn submit_source(&mut self, ids: [u32; 3], index: u32, surface: &Surface, key: u32) -> Result<(), Error> {
        let [a, b, c] = ids.map(|id| self.vertices[id as usize].code);
        if (a | b | c) & INVALID != 0 || a & b & c & OUTSIDE != 0 {
            return Ok(());
        }
        if (a | b | c) & (NEAR | WIDE) == 0 {
            self.triangle(ids, index, surface, key)
        } else {
            self.clip(ids, index, surface, key)
        }
    }

    fn clip(&mut self, ids: [u32; 3], index: u32, surface: &Surface, key: u32) -> Result<(), Error> {
        self.polygon.clear();
        self.polygon.extend(ids.map(|i| self.vertices[i as usize]));
        for plane in 0..5 {
            let reach = |[x, y, z, w]: [f32; 4]| match plane {
                0 => z,
                1 => w * 8. - x,
                2 => w * 8. + x,
                3 => w * 8. - y,
                _ => w * 8. + y,
            };
            self.clipped.clear();
            for (i, &v) in self.polygon.iter().enumerate() {
                let next = self.polygon[(i + 1) % self.polygon.len()];
                let (here, there) = (reach(v.clip), reach(next.clip));
                if here >= 0. {
                    self.clipped.push(v)
                }
                if here >= 0. && there < 0. {
                    self.clipped.push(v.mixed(next, here / (here - there)))
                }
                if here < 0. && there >= 0. {
                    self.clipped.push(next.mixed(v, there / (there - here)))
                }
            }
            std::mem::swap(&mut self.polygon, &mut self.clipped);
            if self.polygon.len() < 3 {
                return Ok(());
            }
        }
        let first = self.vertices.len();
        if self.discarded + first + self.polygon.len() > MAX_TRIANGLES * 3 {
            return Err(Error::Limit);
        }
        for mut v in self.polygon.iter().copied() {
            v.code = 0;
            v.project(self.half);
            if v.code != 0 {
                self.vertices.truncate(first);
                return Ok(());
            }
            self.vertices.push(v);
        }
        let first = first as u32;
        for i in 1..self.polygon.len() as u32 - 1 {
            let piece = if key == 0 { 0 } else { key + i - 1 };
            self.triangle([first, first + i, first + i + 1], index, surface, piece)?
        }
        Ok(())
    }

    fn triangle(&mut self, mut ids: [u32; 3], index: u32, surface: &Surface, key: u32) -> Result<(), Error> {
        let corner = |id: u32| {
            let [x, y, ..] = self.vertices[id as usize].screen;
            [x as f64, y as f64]
        };
        let [p, mut q, mut r] = ids.map(corner);
        let mut area = (q[0] - p[0]) * (r[1] - p[1]) - (q[1] - p[1]) * (r[0] - p[0]);
        let front = area < 0.;
        if !area.is_finite() || area == 0. || (!front && surface.culls) || self.front.is_some_and(|f| f != front) {
            return Ok(());
        }
        if front {
            ids.swap(1, 2);
            std::mem::swap(&mut q, &mut r);
            area = -area;
        }
        let bounds = |i: usize, last: usize| {
            let low = p[i].min(q[i].min(r[i])) - 0.875;
            let high = p[i].max(q[i].max(r[i])) - 0.125;
            let start = low.ceil() as u32 as usize;
            let end = (high as u32 as usize).min(last);
            (high >= 0. && start <= end).then_some((start, end))
        };
        let (Some((min_x, max_x)), Some((min_y, max_y))) = (bounds(0, self.width - 1), bounds(1, self.height - 1))
        else {
            return Ok(());
        };
        let across = [q[1] - r[1], r[1] - p[1], p[1] - q[1]].map(|x| x / area);
        let down = [r[0] - q[0], p[0] - r[0], q[0] - p[0]].map(|x| x / area);
        let offset =
            [q[0] * r[1] - r[0] * q[1], r[0] * p[1] - p[0] * r[1], p[0] * q[1] - q[0] * p[1]].map(|x| x / area);
        let start =
            std::array::from_fn(|i| across[i] * min_x as i32 as f64 + down[i] * min_y as i32 as f64 + offset[i]);
        let corners = ids.map(|id| &self.vertices[id as usize]);
        let z = corners.map(|v| v.screen[2] as f64);
        let inv = corners.map(|v| v.screen[3] as f64);
        let depth = [start, across, down].map(|v| (v[0] * z[0] + v[1] * z[1] + v[2] * z[2]) as f32);
        let turned = !front && surface.flips_back;
        let id = self.triangles.len() + self.faces.len();
        self.references += max_y / BAND - min_y / BAND + 1;
        if id >= MAX_TRIANGLES * 2 || self.references > 64 * 1024 * 1024 {
            return Err(Error::Limit);
        }
        let mut face = Face {
            even: None,
            min_x,
            max_x,
            min_y,
            max_y,
            edges: Edge::ordered([Edge::new(q, r), Edge::new(r, p), Edge::new(p, q)]),
            depth,
        };
        if let Some(color) = self.flat_color {
            face.even = Some(color);
            if id == self.faces.capacity() && id >= 4096 {
                self.faces.try_reserve_exact(id / 4).map_err(|_| Error::Limit)?;
            }
            self.faces.push(face);
        } else {
            let flat = self.uniform(surface, corners, turned);
            let (even, fog_base) = match flat {
                Some(c) if self.linear => (Some(gloss::bytes(c)), None),
                Some(c) if self.light.fogs() => (None, Some(c)),
                Some(c) => (Some(pack(c)), None),
                None => (None, None),
            };
            face.even = even;
            self.flat &= even.is_some();
            if key != 0 {
                self.shader_ids.resize(id, 0);
                self.shader_ids.push(key);
            }
            self.triangles.push(Triangle {
                vertices: ids.map(|i| i + self.diffuse.len() as u32),
                surface: index,
                turned,
                fog_base,
                face,
                weight: std::array::from_fn(|i| ((start[i] + (across[i] + down[i]) * 0.5) * inv[i]) as f32),
                weight_x: std::array::from_fn(|i| (across[i] * inv[i]) as f32),
                weight_y: std::array::from_fn(|i| (down[i] * inv[i]) as f32),
            });
        }
        for band in &mut self.bands[min_y / BAND..=max_y / BAND] {
            band.push(id as u32)
        }
        Ok(())
    }
}

#[test]
fn projection_preserves_the_residual_of_a_nearly_cancelled_translation() {
    let mut view = IDENTITY;
    view[0][0] = -1.;
    view[1][0] = 1. + f32::EPSILON;
    let mut object = IDENTITY;
    object[3][0] = 1.;
    object[3][1] = 1. - f32::EPSILON;
    let matrix = project_instance(view, object);
    assert_eq!(matrix[3][0], -f32::EPSILON * f32::EPSILON);
    assert_eq!(matrix[3][3], 1.);
}
