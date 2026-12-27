use crate::{
    Coverage, Details, Error, Frame, Instance, Mesh, Projected, Surface,
    geometry::{INVALID, NEAR, OUTSIDE, WIDE},
    glyph::GlyphTriangle,
    material::opacity,
    math::*,
};

const SOLID: f32 = 0.999;

struct Draw {
    mesh: Mesh,
    base: u32,
    surface: Surface,
    opacity: f32,
    distance: f32,
    ordinal: usize,
}

#[derive(Default)]
pub(crate) struct Blends {
    draws: Vec<Draw>,
    keys: Vec<u64>,
}

impl Blends {
    pub fn bytes(&self) -> usize {
        self.draws.capacity() * size_of::<Draw>() + self.keys.capacity() * 8
    }
    pub fn clear(&mut self) {
        self.draws.clear();
        self.keys.clear();
    }
}

fn visible([a, b, c]: [&Projected; 3]) -> bool {
    (a.code | b.code | c.code) & INVALID == 0 && a.code & b.code & c.code & OUTSIDE == 0
}

fn area([a, b, c]: [&Projected; 3]) -> f32 {
    let p = sub(b.screen, a.screen);
    let q = sub(c.screen, a.screen);
    p[0] * q[1] - p[1] * q[0]
}

fn clipped_area(v: [&Projected; 3], half: [f32; 2]) -> f32 {
    let mut polygon = [[0.; 4]; 10];
    let mut next = polygon;
    polygon[..3].copy_from_slice(&v.map(|p| p.clip));
    let mut n = 3;
    for plane in 0..5 {
        let reach = |[x, y, z, w]: [f32; 4]| match plane {
            0 => z,
            1 => w - x,
            2 => w + x,
            3 => w - y,
            _ => w + y,
        };
        let mut count = 0;
        for i in 0..n {
            let a = polygon[i];
            let b = polygon[(i + 1) % n];
            let from = reach(a);
            let to = reach(b);
            if count + 1 >= next.len() {
                return 0.;
            }
            if from >= 0. {
                next[count] = a;
                count += 1
            }
            if (from >= 0.) != (to >= 0.) {
                next[count] = mix(a, b, from / (from - to));
                count += 1
            }
        }
        if count < 3 {
            return 0.;
        }
        std::mem::swap(&mut polygon, &mut next);
        n = count;
    }
    let project = |[x, y, _, w]: [f32; 4]| [(x / w + 1.) * half[0], (1. - y / w) * half[1]];
    let mut sum = 0.;
    for i in 0..n {
        let [x, y] = project(polygon[i]);
        let [u, v] = project(polygon[(i + 1) % n]);
        sum += x * v - y * u;
    }
    if sum.is_finite() { sum / 2. } else { 0. }
}

impl Draw {
    fn area(&self, frame: &Frame, limit: f32) -> f32 {
        let mut sum = 0.;
        for &indices in self.mesh.indices().as_chunks::<3>().0 {
            let v = indices.map(|i| &frame.vertices[(self.base + i) as usize]);
            if !visible(v) {
                continue;
            }
            let a = if v.iter().any(|p| p.code & (OUTSIDE | WIDE) != 0) {
                clipped_area(v, [frame.width as f32 * 0.5, frame.height as f32 * 0.5])
            } else {
                area(v) / 2.
            };
            if !self.surface.culls || a < 0. {
                sum += a.abs()
            }
            if sum > limit {
                break;
            }
        }
        sum
    }
    fn sorted(&self, frame: &Frame, keys: &mut Vec<u64>) {
        keys.clear();
        for (i, &indices) in self.mesh.indices().as_chunks::<3>().0.iter().enumerate() {
            let v = indices.map(|i| &frame.vertices[(self.base + i) as usize]);
            if !visible(v) || self.surface.culls && v.iter().all(|p| p.code & (NEAR | WIDE) == 0) && area(v) > 0. {
                continue;
            }
            let z = v[0].clip[2] + v[1].clip[2] + v[2].clip[2];
            let bits = if z.is_finite() { z.to_bits() } else { 0 };
            let key = if bits >> 31 == 1 { bits } else { !bits & 0x7fff_ffff };
            keys.push((key as u64) << 32 | i as u64);
        }
        keys.sort_unstable();
    }
}

impl Frame {
    pub fn add_surface(&mut self, object: &Instance, base: u32, detail: &Details) -> Result<(), Error> {
        let mut resolved;
        let surface = if (self.ascii || self.linear) && object.surface.glyph.is_some() {
            resolved = object.surface.clone();
            resolved.glyph = None;
            &resolved
        } else {
            &object.surface
        };
        let indices = object.mesh.indices();
        if surface.coverage != Coverage::Blend {
            return self.opaque(detail, indices, base, surface);
        }
        let alpha = (object.color >> 24) as f32 / 255.;
        let blends = alpha < SOLID
            || surface.texture.as_ref().is_some_and(|t| !t.is_opaque())
            || object.mesh.vertices().iter().any(|v| v.color >> 24 != 255);
        if !blends {
            return self.opaque(detail, indices, base, &Surface { coverage: Coverage::Opaque, ..surface.clone() });
        }
        if alpha >= SOLID && surface.texture.as_ref().is_none_or(|t| t.has_opaque()) {
            self.opaque(
                detail,
                indices,
                base,
                &Surface { coverage: Coverage::Mask(SOLID + 0.001), ..surface.clone() },
            )?;
        }
        let mut low = [f32::MAX; 3];
        let mut high = [-f32::MAX; 3];
        for &i in indices {
            let v = &self.vertices[(base + i) as usize];
            if v.code & INVALID != 0 {
                continue;
            }
            for k in 0..3 {
                low[k] = low[k].min(v.world[k]);
                high[k] = high[k].max(v.world[k]);
            }
        }
        let delta = sub(scale(add(low, high), 0.5), self.eye);
        let mut clear = surface.clone();
        clear.casts = false;
        self.blends.draws.push(Draw {
            mesh: object.mesh.clone(),
            base,
            surface: clear,
            opacity: alpha,
            distance: dot(delta, delta),
            ordinal: self.blends.draws.len(),
        });
        Ok(())
    }

    fn opaque(&mut self, detail: &Details, indices: &[u32], base: u32, surface: &Surface) -> Result<(), Error> {
        let index = self.surfaces.len() as u32;
        self.surfaces.push(surface.clone());
        let groups = indices.as_chunks::<3>().0;
        if let Some(range) = &surface.shader_range
            && (range.len() != groups.len() || range.end > crate::MAX_TRIANGLES as u32)
        {
            return Err(Error::InvalidMesh);
        }
        for (source, &group) in groups.iter().enumerate() {
            let ids = group.map(|id| base + id);
            if surface.casts && self.light.projection.is_some() {
                let v = ids.map(|i| &self.vertices[i as usize]);
                let world =
                    if self.casters.is_empty() { v.map(|p| p.world) } else { group.map(|i| self.casters[i as usize]) };
                if let Some(glyph) = GlyphTriangle::new(detail, v, surface).filter(|g| g.cutout()) {
                    self.shadow.cast(world, surface.culls, Some(&|w, dx, dy| glyph.casts(w, dx, dy)));
                } else if let Coverage::Mask(cutoff) = surface.coverage {
                    self.shadow.cast(world, surface.culls, Some(&|w, _, _| opacity(v, surface, w) >= cutoff - 0.001));
                } else {
                    self.shadow.cast_later(world, surface.culls)?;
                }
            }
            let key = surface.shader_range.as_ref().map_or(0, |range| (range.start + source as u32) * 8 + 1);
            self.submit_source(ids, index, surface, key)?;
        }
        Ok(())
    }

    pub fn add_blended(&mut self, detail: &Details) -> Result<(), Error> {
        if self.blends.draws.is_empty() {
            return Ok(());
        }
        let mut blends = std::mem::take(&mut self.blends);
        blends.draws.sort_unstable_by(|a, b| a.distance.total_cmp(&b.distance).then(b.ordinal.cmp(&a.ordinal)));
        let mut budget = (self.width * self.height) as f32 * 16.;
        let count = blends
            .draws
            .iter()
            .take_while(|draw| {
                budget -= draw.area(self, budget);
                budget >= 0.
            })
            .count();
        let (kept, rest) = blends.draws.split_at_mut(count);
        for draw in rest {
            draw.surface.coverage =
                Coverage::Mask(if draw.surface.texture.is_some() { 0.5 * draw.opacity } else { 0. });
            self.opaque(detail, draw.mesh.indices(), draw.base, &draw.surface)?;
        }
        self.first_blend = self.triangles.len();
        for draw in kept.iter().rev() {
            draw.sorted(self, &mut blends.keys);
            let index = self.surfaces.len() as u32;
            self.surfaces.push(draw.surface.clone());
            let indices = draw.mesh.indices().as_chunks::<3>().0;
            let start = usize::from(draw.surface.culls);
            for side in start..2 {
                self.front = Some(side == 1);
                for &key in &blends.keys {
                    self.submit(indices[key as u32 as usize].map(|i| i + draw.base), index, &draw.surface)?;
                }
            }
            self.front = None;
        }
        blends.clear();
        self.blends = blends;
        Ok(())
    }
}

pub(crate) fn over(color: u32, under: u32, alpha: f32) -> u32 {
    let source = color.to_le_bytes();
    let target = under.to_le_bytes();
    u32::from_le_bytes(std::array::from_fn(|i| {
        (source[i] as f32 * alpha + 0.5 + target[i] as f32 * (1. - alpha)) as u8
    }))
}
