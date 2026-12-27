use crate::block::{Block, at, put};
use crate::geometry::Edge;
use crate::math::{add, at_most, cross, dot, floor, scale, unit};
use crate::{Error, MAX_LANES, Matrix};
use std::thread;

const SIDE: usize = 1024;
const OVERDRAW: isize = 16;
const OUTSIDE: u32 = u32::MAX;
const BORDER: u32 = OUTSIDE - 1;
const STRIP: usize = 32;
const STRIPS: usize = SIDE / STRIP;
const MAX_WAITING: usize = 1 << 16;
const CASTER_WORK: usize = 64;
const LANE_WORK: usize = 1 << 17;

#[derive(Debug, Clone, Copy)]
pub struct ShadowProjection {
    pub matrix: Matrix,
    pub texel: f32,
    pub bias: f32,
}

#[derive(Debug, Default)]
pub struct ShadowMap {
    columns: [[f32; 3]; 4],
    offset: f32,
    bias: f32,
    depth: Vec<f32>,
    remaining: isize,
    waiting: Vec<Caster>,
    work: usize,
    lanes: usize,
    is_stale: bool,
}

#[derive(Debug, Clone, Copy)]
struct Caster {
    points: [[f32; 3]; 3],
    top: u16,
    bottom: u16,
}

type Coverage<'a> = &'a dyn Fn([f32; 3], [f32; 3], [f32; 3]) -> bool;

impl ShadowMap {
    pub fn begin(&mut self, projection: ShadowProjection) -> Result<(), Error> {
        self.restart(projection, 1)?;
        self.clear();
        Ok(())
    }

    fn clear(&mut self) {
        if std::mem::take(&mut self.is_stale) {
            self.depth.fill(1.);
        }
    }

    pub(crate) fn restart(&mut self, projection: ShadowProjection, lanes: usize) -> Result<(), Error> {
        let half = SIDE as f32 * 0.5;
        self.columns = projection.matrix.map(|[x, y, z, _]| [x * half, y * -half, z]);
        self.columns[3] = add(self.columns[3], [half, half, 0.]);
        self.offset = projection.texel * 1.5;
        self.bias = projection.bias;
        self.remaining = (SIDE * SIDE) as isize * OVERDRAW;
        if self.depth.is_empty() {
            self.depth.try_reserve_exact(SIDE * SIDE).map_err(|_| Error::Limit)?;
            self.depth.resize(SIDE * SIDE, 1.);
            self.is_stale = false;
        } else {
            self.is_stale = true;
        }
        self.waiting.clear();
        self.work = 0;
        self.lanes = lanes.clamp(1, MAX_LANES);
        Ok(())
    }

    pub fn bytes(&self) -> usize {
        self.depth.capacity() * size_of::<f32>() + self.waiting.capacity() * size_of::<Caster>()
    }

    #[inline(always)]
    fn project(&self, point: [f32; 3]) -> [f32; 3] {
        let [x, y, z, origin] = self.columns;
        std::array::from_fn(|i| x[i] * point[0] + y[i] * point[1] + z[i] * point[2] + origin[i])
    }

    pub fn card_axes(direction: [f32; 3]) -> ([f32; 3], [f32; 3]) {
        let across = cross([0., 1., 0.], direction);
        let right = if dot(across, across).sqrt() > 1e-3 { unit(across) } else { [1., 0., 0.] };
        (right, cross(direction, right))
    }

    pub fn cast(&mut self, world: [[f32; 3]; 3], culls: bool, coverage: Option<Coverage<'_>>) {
        if self.is_empty() {
            return;
        }
        if let Some(caster) = Caster::new(world.map(|v| self.project(v)), culls) {
            self.clear();
            let mut strips = self.depth.chunks_exact_mut(STRIP * SIDE).map(Some);
            let mut strips = std::array::from_fn(|_| strips.next().flatten());
            self.remaining = caster.draw(&mut strips, coverage, self.remaining);
        }
    }

    pub(crate) fn cast_later(&mut self, world: [[f32; 3]; 3], culls: bool) -> Result<(), Error> {
        if self.is_empty() {
            return Ok(());
        }
        if let Some(caster) = Caster::new(world.map(|v| self.project(v)), culls) {
            self.waiting.try_reserve(1).map_err(|_| Error::Limit)?;
            self.waiting.push(caster);
            self.work += CASTER_WORK + caster.area();
            if self.waiting.len() == MAX_WAITING {
                return self.settle();
            }
        }
        Ok(())
    }

    pub(crate) fn settle(&mut self) -> Result<(), Error> {
        if self.is_empty() {
            return Ok(());
        }
        let count = (self.work / LANE_WORK).clamp(1, self.lanes);
        let (casters, is_stale, budget) = (&self.waiting, std::mem::take(&mut self.is_stale), self.remaining);
        let mut lanes: [[Option<&mut [f32]>; STRIPS]; MAX_LANES] = Default::default();
        for (i, strip) in self.depth.chunks_exact_mut(STRIP * SIDE).enumerate() {
            lanes[i % count][i] = Some(strip);
        }
        let draw = move |strips: &mut [Option<&mut [f32]>; STRIPS]| {
            if is_stale {
                strips.iter_mut().flatten().for_each(|strip| strip.fill(1.));
            }
            casters.iter().try_fold(budget, |left, caster| {
                let left = caster.draw(strips, None, left);
                if left < 0 { Err(left) } else { Ok(left) }
            })
        };
        let spent = thread::scope(|scope| {
            let (own, others) = lanes[..count].split_at_mut(1);
            let mut started = [const { None }; MAX_LANES];
            for (thread, strips) in started.iter_mut().zip(others) {
                let work = thread::Builder::new().spawn_scoped(scope, move || draw(strips));
                *thread = Some(work.map_err(|_| Error::Worker)?);
            }
            let left = |lane: Result<isize, isize>| lane.unwrap_or_else(|left| left);
            let mut spent = budget - left(draw(&mut own[0]));
            for thread in started.into_iter().flatten() {
                spent += budget - left(thread.join().map_err(|_| Error::Worker)?);
            }
            Ok(spent)
        })?;
        self.remaining -= spent;
        self.waiting.clear();
        self.work = 0;
        Ok(())
    }

    pub fn visibility(&self, world: [f32; 3], normal: [f32; 3]) -> f32 {
        if self.is_empty() {
            return 1.;
        }
        let spot = self.spot(world, normal);
        let texel = texel(spot);
        if texel == OUTSIDE { 1. } else { faded(spot, self.share(texel, spot)) }
    }

    pub(crate) fn show_rows(&self, block: &mut Block) {
        let count = block.length();
        block.shown[..count].fill(1.);
        if self.is_empty() {
            return;
        }
        for i in 0..count {
            let spot = self.spot(at(&block.world, i), at(&block.normal, i));
            put(spot, i, &mut block.spot);
            block.texels[i] = if block.sun[i] > 0. { texel(spot) } else { OUTSIDE };
        }
        for i in 0..count {
            if block.texels[i] != OUTSIDE {
                block.shown[i] = self.share(block.texels[i], at(&block.spot, i));
            }
        }
        for i in 0..count {
            let shown = faded(at(&block.spot, i), block.shown[i]);
            block.shown[i] = if block.texels[i] == OUTSIDE { 1. } else { shown };
        }
    }

    #[cfg(test)]
    pub(crate) fn plain_visibility(&self, world: [f32; 3]) -> f32 {
        let [x, y, z] = self.project(world);
        let side = SIDE as f32;
        if !(x > 0. && x < side && y > 0. && y < side && z < 1.) {
            return 1.;
        }
        let texel = |v: f32| (v as isize).clamp(0, SIDE as isize - 1) as usize;
        let [a, b, c, d] = [(-1.25, -1.25), (0.25, -1.25), (-1.25, 0.25), (0.25, 0.25)].map(|(dx, dy)| {
            let (left, top) = ((x + dx).floor(), (y + dy).floor());
            let line = |row: f32| {
                let lit = [left, left + 1.].map(|x| z - self.bias < self.depth[texel(row) * SIDE + texel(x)]);
                let [a, b] = lit.map(|lit| if lit { 1. } else { 0. });
                a + (b - a) * (x + dx - left)
            };
            let (upper, lower) = (line(top), line(top + 1.));
            upper + (lower - upper) * (y + dy - top)
        });
        let fade = (x.min(side - x).min(y.min(side - y)) * (24. / side)).min(1.);
        1. + (((a + b) + (c + d)) * 0.25 - 1.) * fade
    }

    fn is_empty(&self) -> bool {
        self.remaining < 0 || self.depth.is_empty()
    }

    #[inline(always)]
    fn spot(&self, world: [f32; 3], normal: [f32; 3]) -> [f32; 3] {
        self.project(add(world, scale(normal, self.offset)))
    }

    #[inline(always)]
    fn share(&self, texel: u32, spot: [f32; 3]) -> f32 {
        let reference = spot[2] - self.bias;
        let even = self.depth.get(texel as usize..).and_then(|depths| even_share(depths, reference));
        even.unwrap_or_else(|| self.mixed_share(spot, reference))
    }

    fn mixed_share(&self, [x, y, _]: [f32; 3], reference: f32) -> f32 {
        let bound = |v: f32| (v as isize).clamp(0, SIDE as isize - 1) as usize;
        let lit = |x: f32, y: f32| f32::from(u8::from(reference < self.depth[bound(y) * SIDE + bound(x)]));
        let mix = |x: f32, y: f32| {
            let (i, j) = (floor(x), floor(y));
            let [upper, lower] = [j, j + 1.].map(|j| {
                let first = lit(i, j);
                first + (lit(i + 1., j) - first) * (x - i)
            });
            upper + (lower - upper) * (y - j)
        };
        let (left, right) = (x - 1.25, x + 0.25);
        let (top, bottom) = (y - 1.25, y + 0.25);
        ((mix(left, top) + mix(right, top)) + (mix(left, bottom) + mix(right, bottom))) * 0.25
    }
}

fn plane([x, y, _]: [f32; 3]) -> [f64; 2] {
    [x as f64, y as f64]
}

fn turn(p: [f64; 2], q: [f64; 2], r: [f64; 2]) -> f64 {
    (q[0] - p[0]) * (r[1] - p[1]) - (q[1] - p[1]) * (r[0] - p[0])
}

#[inline(always)]
fn ceil(x: f64) -> usize {
    let whole = x as i32;
    (whole + i32::from(f64::from(whole) < x)) as usize
}

impl Caster {
    fn new(points: [[f32; 3]; 3], culls: bool) -> Option<Self> {
        let [p, q, r] = points.map(plane);
        let turn = turn(p, q, r);
        if !turn.is_finite() || turn == 0. || (culls && turn > 0.) {
            return None;
        }
        let low = p[1].min(q[1]).min(r[1]) - 0.5;
        let high = p[1].max(q[1]).max(r[1]) - 0.5;
        if low > (SIDE - 1) as f64
            || high < 0.
            || p[0].min(q[0]).min(r[0]) >= SIDE as f64
            || p[0].max(q[0]).max(r[0]) < 0.
        {
            return None;
        }
        let top = ceil(low.max(0.)) as u16;
        let bottom = high.min((SIDE - 1) as f64) as u16;
        (top <= bottom).then_some(Self { points, top, bottom })
    }

    fn area(&self) -> usize {
        let [a, b, c] = self.points.map(|p| p[0].clamp(0., SIDE as f32));
        let across = a.max(b).max(c) - a.min(b).min(c);
        usize::from(self.bottom - self.top + 1) * across as usize / 2
    }

    fn draw(
        &self,
        strips: &mut [Option<&mut [f32]>; STRIPS],
        coverage: Option<Coverage<'_>>,
        mut remaining: isize,
    ) -> isize {
        let (top, bottom) = (usize::from(self.top), usize::from(self.bottom));
        let (from, to) = (top / STRIP, bottom / STRIP);
        if strips[from..=to].iter().all(Option::is_none) {
            return remaining;
        }
        let [first, second, third] = self.points;
        let [p, mut q, mut r] = self.points.map(plane);
        let turn = turn(p, q, r);
        let flipped = turn < 0.;
        let area = turn.abs();
        let mut dz1 = second[2] as f64 - first[2] as f64;
        let mut dz2 = third[2] as f64 - first[2] as f64;
        if flipped {
            std::mem::swap(&mut q, &mut r);
            std::mem::swap(&mut dz1, &mut dz2);
        }
        let across = (dz1 * (r[1] - p[1]) - dz2 * (q[1] - p[1])) / area;
        let down = (dz2 * (q[0] - p[0]) - dz1 * (r[0] - p[0])) / area;
        let slope_bias = (2.5 * across.abs().max(down.abs()) + f32::EPSILON as f64 * 2.).min(0.02);
        let edges = [Edge::new(p, q), Edge::new(q, r), Edge::new(r, p)];
        let gradient = |parts: [f64; 3]| {
            let mut v = parts.map(|n| (n / area) as f32);
            if flipped {
                v.swap(1, 2);
            }
            v
        };
        let coverage = coverage.map(|covers| {
            let dx = gradient([q[1] - r[1], r[1] - p[1], p[1] - q[1]]);
            let dy = gradient([r[0] - q[0], p[0] - r[0], q[0] - p[0]]);
            (covers, dx, dy)
        });
        for index in from..=to {
            let Some(strip) = strips[index].as_deref_mut() else { continue };
            let start = index * STRIP;
            let rows = top.max(start)..(bottom + 1).min(start + STRIP);
            remaining -= rows.len() as isize;
            for row in rows {
                let line = row as f64 + 0.5;
                let mut left = 0.;
                let mut right = SIDE as f64;
                for edge in edges {
                    edge.clip(line, 0.5, &mut left, &mut right);
                }
                if left >= right {
                    continue;
                }
                let first_column = ceil(left);
                let end = ceil(right);
                remaining -= (end - first_column) as isize;
                if remaining < 0 {
                    return remaining;
                }
                let initial = first[2] as f64 + down * (line - p[1]) + across * (first_column as f64 + 0.5 - p[0]);
                let base = (row - start) * SIDE;
                let pixels = &mut strip[base + first_column..base + end];
                if let Some((covers, dx, dy)) = coverage {
                    let origin = add([1., 0., 0.], scale(dy, (line - p[1]) as f32));
                    for (i, depth) in pixels.iter_mut().enumerate() {
                        let z = initial + i as f64 * across;
                        let value = (z + slope_bias) as f32;
                        if z >= 0. && value < *depth {
                            let step = ((first_column + i) as f64 + 0.5 - p[0]) as f32;
                            if covers(add(origin, scale(dx, step)), dx, dy) {
                                *depth = value;
                            }
                        }
                    }
                } else {
                    for (i, depth) in pixels.iter_mut().enumerate() {
                        let z = initial + i as i32 as f64 * across;
                        let value = (z + slope_bias) as f32;
                        *depth = if (z >= 0.) & (value < *depth) { value } else { *depth };
                    }
                }
            }
        }
        remaining
    }
}

#[inline(always)]
fn texel([x, y, z]: [f32; 3]) -> u32 {
    let side = SIDE as f32;
    let cell = |v: f32| (floor(v) + 12_582_912.).to_bits().wrapping_sub(0x4b40_0000);
    let (column, row) = (cell(x - 1.25), cell(y - 1.25));
    let last = SIDE as u32 - 3;
    let texel = if (column < last) & (row < last) { row.wrapping_mul(SIDE as u32) + column } else { BORDER };
    if (x > 0.) & (x < side) & (y > 0.) & (y < side) & (z < 1.) { texel } else { OUTSIDE }
}

#[inline(always)]
fn even_share(depths: &[f32], reference: f32) -> Option<f32> {
    let depths = depths.first_chunk::<{ 3 * SIDE + 4 }>()?;
    let mut nearest = [f32::INFINITY; 4];
    let mut farthest = [f32::NEG_INFINITY; 4];
    for j in 0..4 {
        for i in 0..4 {
            let depth = depths[j * SIDE + i];
            nearest[i] = if depth < nearest[i] { depth } else { nearest[i] };
            farthest[i] = if depth > farthest[i] { depth } else { farthest[i] };
        }
    }
    if nearest.map(|depth| reference < depth) == [true; 4] {
        Some(1.)
    } else if farthest.map(|depth| reference < depth) == [false; 4] {
        Some(0.)
    } else {
        None
    }
}

#[inline(always)]
fn faded([x, y, _]: [f32; 3], share: f32) -> f32 {
    let side = SIDE as f32;
    let border = at_most(at_most(x, side - x), at_most(y, side - y));
    1. + (share - 1.) * at_most(border * (24. / side), 1.)
}

#[test]
fn waiting_casters_draw_the_map_of_casters_drawn_at_once_with_any_number_of_lanes() {
    let mut seed = 882_u64;
    let mut dice = |low: f32, high: f32| {
        seed = seed.wrapping_mul(6_364_136_223_846_793_005).wrapping_add(1_442_695_040_888_963_407);
        low + (high - low) * (seed >> 40) as f32 / 16_777_216.
    };
    let matrix = [[1., 0., 0., 0.], [0., 1., 0., 0.], [0., 0., 1., 0.], [0., 0., 0., 1.]];
    let projection = ShadowProjection { matrix, texel: 0., bias: 0.001 };
    for (count, size) in [(0, 0.), (9_000, 0.03), (400, 0.6), (12, 3.), (70_000, 0.01), (200, 90.)] {
        let casters: Vec<_> = (0..count)
            .map(|i| {
                let [x, y] = [dice(-1.1, 1.1), dice(-1.1, 1.1)];
                let odd = [f32::NAN, f32::INFINITY, 1e30][i % 3];
                let mut points = [(); 3].map(|_| [x + dice(-size, size), y + dice(-size, size), dice(-0.2, 1.1)]);
                if i % 97 == 5 {
                    points[i % 3][i % 2] = odd;
                }
                (points, i % 2 == 0)
            })
            .collect();
        let mut plain = ShadowMap::default();
        plain.begin(projection).expect("map");
        casters.iter().for_each(|&(points, culls)| plain.cast(points, culls, None));
        assert_eq!(plain.is_empty(), size == 90.);
        let mut map = ShadowMap::default();
        for lanes in [1, 2, 3, 6, 6] {
            map.restart(projection, lanes).expect("map");
            for &(points, culls) in &casters {
                map.cast_later(points, culls).expect("caster");
            }
            map.settle().expect("lanes");
            assert_eq!(map.is_empty(), plain.is_empty());
            if !plain.is_empty() {
                assert_eq!(map.remaining, plain.remaining);
                assert!(map.depth.iter().zip(&plain.depth).all(|(a, b)| a.to_bits() == b.to_bits()), "{lanes}");
            }
        }
    }
}
