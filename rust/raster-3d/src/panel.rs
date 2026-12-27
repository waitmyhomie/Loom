use crate::math::{add, dot, interpolate, mix, mul, scale, shares, sub, transform, unit, xyz};
use crate::{Error, Frame, IDENTITY, Matrix, Projected, Scene, ShadowMap, Surface, Texture, View, ascii_info};

#[derive(Clone, Debug)]
pub struct Panel {
    pub picture: Texture,
    pub extent: [f32; 2],
    pub world: Matrix,
    pub color: u32,
    pub bevel: f32,
    pub shade: f32,
    pub lit: bool,
    pub casts: bool,
    pub receives: bool,
    pub ascii_style: u8,
    pub ascii_set: u8,
}

impl Panel {
    pub fn with_shade(mut self, shade: f32) -> Self {
        self.shade = if shade > 0. { shade.min(1.) } else { 0. };
        self
    }

    pub fn new(picture: Texture) -> Self {
        Self {
            extent: [picture.width() as f32, picture.height() as f32],
            picture,
            world: IDENTITY,
            color: u32::MAX,
            bevel: 0.,
            shade: 1.,
            lit: false,
            casts: false,
            receives: true,
            ascii_style: 0,
            ascii_set: 0,
        }
    }
}

const QUARTER: f32 = f32::from_bits(0x3fc9_0fda);

struct Stops {
    flat: f32,
    count: usize,
}
impl Stops {
    fn new(flat: f32) -> Self {
        Self { flat, count: ((20. * (1. - flat)).ceil() as usize).clamp(2, 20) }
    }
    fn len(&self) -> usize {
        2 * self.count + 1 + usize::from(self.flat > 0.)
    }
    fn at(&self, i: usize) -> f32 {
        let half = |step| self.flat + (1. - self.flat) * step as f32 / self.count as f32;
        if i <= self.count { -half(self.count - i) } else { half(i - self.count - usize::from(self.flat > 0.)) }
    }
}

struct Bend {
    sides: [[f32; 3]; 3],
    centre: [f32; 3],
    core: [f32; 3],
    radius: f32,
    extent: [f32; 2],
    flat: [f32; 2],
}

impl Bend {
    fn new(world: Matrix, bevel: f32) -> Self {
        let side = |v| {
            let p = xyz(v);
            let length = dot(p, p).sqrt().max(1e-6);
            (p.map(|a| a / length), length)
        };
        let (x, w) = side(world[0]);
        let (y, h) = side(world[1]);
        let (z, _) = side(world[2]);
        let depth = w * 0.5;
        let radius = (bevel * w).min(w.min(h) * 0.5);
        let core = [w * 0.5 - radius, h * 0.5 - radius, depth - radius];
        let flat = [core[0], core[1]].map(|v| v / (v + radius * QUARTER));
        Self { sides: [x, y, z], centre: sub(xyz(world[3]), scale(z, depth)), core, radius, extent: [w, h], flat }
    }

    fn reach(&self, i: usize, at: f32) -> (f32, f32) {
        let share = at.abs().min(1.);
        let flat = self.flat[i];
        let inner = self.core[i];
        if share > flat {
            (inner, self.radius * ((share - flat) / (1. - flat).max(1e-6) * QUARTER).sin())
        } else {
            (share / flat.max(1e-6) * inner, 0.)
        }
    }

    fn place(&self, x: f32, y: f32) -> ([f32; 3], [f32; 3], [f32; 2]) {
        let (run_x, out_x) = self.reach(0, x);
        let (run_y, out_y) = self.reach(1, y);
        let mut out = [out_x, out_y];
        let square = |[x, y]: [f32; 2]| x * x + y * y;
        let length = square(out).sqrt();
        if length > self.radius {
            out = scale(out, self.radius / length)
        }
        let lift = (self.radius * self.radius - square(out)).max(0.).sqrt();
        let side = [x, y].map(|d| if d < 0. { -1. } else { 1. });
        let place = mul(side, add([run_x, run_y], out));
        let bent = interpolate(self.sides, [side[0] * out[0], side[1] * out[1], lift]);
        let world = add(
            add(add(self.centre, scale(self.sides[0], place[0])), scale(self.sides[1], place[1])),
            scale(self.sides[2], self.core[2] + lift),
        );
        let normal = bent.map(|v| v / self.radius.max(1e-6));
        let uv = [place[0] / self.extent[0] + 0.5, 0.5 - place[1] / self.extent[1]];
        (world, normal, uv)
    }

    fn normal(&self, world: [f32; 3], eye: [f32; 3]) -> Option<[f32; 3]> {
        let offset = sub(world, self.centre);
        let local = self.sides.map(|s| dot(offset, s));
        let out = std::array::from_fn(|i| local[i] - local[i].min(self.core[i]).max(-self.core[i]));
        let length = dot(out, out).sqrt();
        let n = if length > 1e-6 { out.map(|v| v / length) } else { [0., 0., 1.] };
        let towards_eye = sub(eye, world);
        let view = towards_eye.map(|v| v / dot(towards_eye, towards_eye).sqrt());
        let own = n[2] + dot(self.sides[2], view) + 0.008;
        for (&d, side) in n[..2].iter().zip(self.sides) {
            let x = dot(side, view);
            if d > 0.0005 && d + x > own || -d > 0.0005 && -d - x > own {
                return None;
            }
        }
        Some(interpolate(self.sides, n))
    }
}

pub(crate) struct Paint {
    picture: Texture,
    extent: [f32; 2],
    pub(crate) surface: Surface,
    tint: [f32; 3],
    shade: f32,
    bend: Option<Bend>,
}

pub(crate) struct PanelSample {
    color: [f32; 4],
    pub info: [u8; 4],
}

impl PanelSample {
    #[inline]
    pub fn blend(&self, over: u32) -> u32 {
        let under = over.to_le_bytes();
        let keep = 1. - self.color[3];
        u32::from_le_bytes(std::array::from_fn(|i| (self.color[i] * 255. + f32::from(under[i]) * keep + 0.5) as u8))
    }
}

impl Paint {
    pub fn shade(
        &self,
        view: &View,
        shadow: Option<&ShadowMap>,
        corners: [&Projected; 3],
        weight: [f32; 3],
        turned: bool,
    ) -> Option<PanelSample> {
        let share = shares(weight);
        let world = interpolate(corners.map(|v| v.world), share);
        let normal = if let Some(bend) = &self.bend {
            bend.normal(world, view.eye)?
        } else {
            interpolate(corners.map(|v| v.normal), share)
        };
        let uv = interpolate(corners.map(|v| v.uv), share);
        let texel = self.picture.at_extent(uv, self.extent);
        let alpha = texel[3];
        if alpha < 0.004 {
            return None;
        }
        let base = mul(xyz(texel).map(|v| v / alpha), self.tint);
        let facing = if turned { normal.map(|v| -v) } else { normal };
        let light = &view.light;
        let lit = light.fogged(view.eye, light.color(view.eye, &self.surface, base, 1., world, facing, shadow), world);
        let [r, g, b] = scale(mix(base, lit, self.shade), alpha).map(|v| v.clamp(0., 1.));
        let info = if view.ascii {
            ascii_info(self.surface.ascii_style, self.surface.ascii_set, view.eye, world, normal)
        } else {
            [0; 4]
        };
        Some(PanelSample { color: [r, g, b, alpha], info })
    }
}

impl Frame {
    pub fn add_panels(&mut self, scene: &Scene) -> Result<(), Error> {
        self.panels.clear();
        if scene.view.linear {
            return Ok(());
        }
        if scene.detail.panels.len() > 65_536 {
            return Err(Error::Limit);
        }
        self.panels.try_reserve(scene.detail.panels.len()).map_err(|_| Error::Limit)?;
        for panel in &scene.detail.panels {
            if panel.picture.width().max(panel.picture.height()) > 1 << 22 {
                return Err(Error::InvalidTexture);
            }
            if panel.shade.is_nan() || !panel.world.iter().flatten().chain(&panel.extent).all(|v| v.is_finite()) {
                continue;
            }
            let surface = Surface {
                culls: false,
                flips_back: true,
                casts: false,
                receives: panel.receives,
                ascii_style: panel.ascii_style & 7,
                ascii_set: panel.ascii_set & 7,
                ..Surface::new(u8::from(panel.lit), 0, 0)
            };
            let index = self.panels.len() as u32;
            let [x, y, z, middle] = panel.world.map(xyz);
            let (x, y) = (scale(x, 0.5), scale(y, 0.5));
            let (left, right) = (sub(middle, x), add(middle, x));
            let corners = [sub(left, y), sub(right, y), add(right, y), add(left, y)];
            if panel.casts && scene.view.light.projection.is_some() {
                self.shadow.cast_later([corners[0], corners[1], corners[2]], false)?;
                self.shadow.cast_later([corners[0], corners[2], corners[3]], false)?;
            }
            let base = self.vertices.len() as u32;
            let mut place = |world: [f32; 3], normal, uv| {
                let clip = transform(scene.view.view_proj, [world[0], world[1], world[2], 1.]);
                self.push_vertex(Projected { clip, world, normal, uv, color: [1.; 4], ..Projected::default() })
            };
            let bend = (panel.bevel > 0.).then(|| Bend::new(panel.world, panel.bevel));
            if let Some(bend) = &bend {
                let [across, down] = bend.flat.map(Stops::new);
                for j in 0..down.len() {
                    for i in 0..across.len() {
                        let (world, normal, uv) = bend.place(across.at(i), down.at(j));
                        place(world, normal, uv)?;
                    }
                }
                let columns = across.len() as u32;
                for row in 0..down.len() as u32 - 1 {
                    for column in 0..columns - 1 {
                        let i = base + row * columns + column;
                        let below = i + columns;
                        self.submit([i, i + 1, below + 1], index, &surface)?;
                        self.submit([i, below + 1, below], index, &surface)?;
                    }
                }
            } else {
                let normal = unit(z);
                for (corner, uv) in corners.into_iter().zip([[0., 1.], [1., 1.], [1., 0.], [0., 0.]]) {
                    place(corner, normal, uv)?;
                }
                self.submit([base, base + 1, base + 2], index, &surface)?;
                self.submit([base, base + 2, base + 3], index, &surface)?;
            }
            self.panels.push(Paint {
                picture: panel.picture.clone(),
                extent: panel.extent,
                surface,
                tint: xyz(panel.color.to_le_bytes().map(|v| f32::from(v) / 255.)),
                shade: panel.shade.clamp(0., 1.),
                bend,
            });
        }
        Ok(())
    }
}
