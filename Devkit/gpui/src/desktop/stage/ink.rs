use super::{Bounds, Corners, CornerCurve, Group, Item, Pixels, Shape, Stage, loom_glass_supported, media};
use gpui::{BgraImage, ImageFrame, RenderImage};
use std::{collections::HashMap, sync::Arc, time::Duration};

#[derive(Default)]
pub(super) struct Inks {
    colors: HashMap<usize, Option<[u8; 4]>>,
    held: HashMap<(usize, [u8; 4]), (Arc<RenderImage>, bool)>,
}

fn only_color(image: &RenderImage) -> Option<[u8; 4]> {
    let (pixels, _) = image.as_bytes(0).filter(|_| image.frame_count() == 1)?.as_chunks::<4>();
    let first = *pixels.first().filter(|pixel| pixel[3] == 255)?;
    pixels.iter().all(|pixel| *pixel == first).then_some(first)
}

fn inked(mask: &RenderImage, color: [u8; 4]) -> Option<Arc<RenderImage>> {
    let shades: [[u8; 4]; 256] = std::array::from_fn(|alpha| color.map(|channel| ((usize::from(channel) * alpha + 127) / 255) as u8));
    let size = mask.size(0);
    let pixels: Vec<_> = mask.as_bytes(0)?.as_chunks::<4>().0.iter().map(|pixel| shades[usize::from(pixel[3])]).collect();
    let image = BgraImage::keep_premultiplied(size.width.0 as u32, size.height.0 as u32, pixels.into_flattened()).ok()?;
    Some(Arc::new(RenderImage::from_frames([ImageFrame { image, delay: Duration::ZERO }])))
}

impl Inks {
    fn color(&mut self, image: &RenderImage) -> Option<[u8; 4]> {
        *self.colors.entry(image.id.0).or_insert_with(|| only_color(image))
    }

    fn ink(&mut self, mask: &RenderImage, color: [u8; 4]) -> Option<Arc<RenderImage>> {
        if let Some((image, used)) = self.held.get_mut(&(mask.id.0, color)) {
            *used = true;
            return Some(Arc::clone(image));
        }
        let image = inked(mask, color)?;
        self.held.insert((mask.id.0, color), (Arc::clone(&image), true));
        Some(image)
    }

    pub(super) fn sweep(&mut self, mut retire: impl FnMut(Arc<RenderImage>)) {
        for (_, (image, _)) in self.held.extract_if(|_, (image, used)| !std::mem::take(used) && Arc::strong_count(image) == 1) {
            retire(image);
        }
        if self.colors.len() >= 2048 {
            self.colors.clear();
        }
    }
}

fn picture(item: &Item) -> Option<&media::Draw> {
    let Shape::Image(draw) = &item.shape else { return None };
    (draw.radii == Corners::default() && item.curve == CornerCurve::Circular).then_some(draw)
}

fn holds(outer: &Bounds<Pixels>, inner: &Bounds<Pixels>) -> bool {
    inner.is_empty() || outer.intersect(inner) == *inner
}

impl Stage {
    pub(super) fn ink_mask(&mut self, start: usize) -> bool {
        if !loom_glass_supported() {
            return false;
        }
        #[cfg(test)]
        if !INKS.get() {
            return false;
        }
        let Some([below, content, next, masks @ ..]) = self.frame.items.get(start..) else { return false };
        let [Shape::Group(Group::Keep { clears: false }, _), Shape::Group(Group::Keep { clears: true }, _)] = [&below.shape, &next.shape] else { return false };
        let Some(fill) = picture(content).filter(|fill| fill.opacity >= 1.) else { return false };
        let filled = fill.bounds.intersect(&fill.image).intersect(&content.clip);
        let covered = |item: &Item| picture(item).is_some_and(|mask| holds(&filled, &mask.bounds.intersect(&mask.image).intersect(&item.clip)));
        if masks.is_empty() || !masks.iter().all(covered) {
            return false;
        }
        let Some(color) = self.inks.color(&fill.data) else { return false };
        let inked: Option<Vec<_>> = masks.iter().map(|item| {
            let mask = picture(item)?;
            let data = self.inks.ink(&mask.data, color)?;
            Some(Item { clip: item.clip, curve: item.curve, shape: Shape::Image(media::Draw { bounds: mask.bounds, image: mask.image, radii: mask.radii, opacity: mask.opacity, data }) })
        }).collect();
        let Some(inked) = inked else { return false };
        self.frame.items.truncate(start);
        self.frame.items.extend(inked);
        true
    }
}

#[cfg(all(test, feature = "capture"))]
mod tests {
    use super::*;
    use super::super::{loom_group_begin, loom_group_end, loom_group_next, loom_quad, rect};
    use crate::desktop::blend::capture::shot_at;
    use std::{cell::{Cell, RefCell}, sync::OnceLock};

    thread_local! {
        static CASE: Cell<([u8; 4], bool, f32, f32)> = const { Cell::new(([0; 4], false, 0., 1.)) };
        static MADE: RefCell<Vec<Arc<RenderImage>>> = const { RefCell::new(Vec::new()) };
    }

    fn made(side: usize, pixel: impl Fn(usize, usize) -> [u8; 4]) -> Arc<RenderImage> {
        let pixels: Vec<_> = (0..side * side).map(|at| pixel(at % side, at / side)).collect();
        let image = BgraImage::keep_premultiplied(side as u32, side as u32, pixels.into_flattened()).unwrap();
        Arc::new(RenderImage::from_frames([ImageFrame { image, delay: Duration::ZERO }]))
    }

    fn bubble() -> Arc<RenderImage> {
        static BUBBLE: OnceLock<Arc<RenderImage>> = OnceLock::new();
        Arc::clone(BUBBLE.get_or_init(|| made(72, |x, y| {
            let inside = |x: f32, y: f32| {
                let near = |v: f32| (17. - v).max(v - 55.).max(0.);
                near(x - 4.).max(0.).hypot(near(y)) < 17. || (y > 55. && x < 20. && x > (71. - y) * 0.6 && y < 71.)
            };
            let hits = (0..64).filter(|at| inside(x as f32 + (at % 8) as f32 / 8. + 0.0625, y as f32 + (at / 8) as f32 / 8. + 0.0625)).count();
            [0, 0, 0, (hits * 255 / 64) as u8]
        })))
    }

    fn part(x: f32, y: f32, w: f32, h: f32, opacity: f32) {
        let (mask, scale) = (bubble(), super::super::scale());
        let snap = |v: f32| (v * scale).round() / scale;
        let columns = [x, snap(x + 18.), snap(x + w - 10.), x + w];
        let rows = [y, snap(y + 14.), snap(y + h - 16.), y + h];
        let (across, down) = ([0., 18., 26., 36.], [0., 14., 20., 36.]);
        for (r, c) in (0..3).flat_map(|r| (0..3).map(move |c| (r, c))) {
            let place = [columns[c], rows[r], columns[c + 1] - columns[c], rows[r + 1] - rows[r]];
            let zoom = [place[2] / (across[c + 1] - across[c]), place[3] / (down[r + 1] - down[r])];
            let image = rect(place[0] - across[c] * zoom[0], place[1] - down[r] * zoom[1], 36. * zoom[0], 36. * zoom[1]);
            super::super::image(media::Draw { bounds: rect(place[0], place[1], place[2], place[3]), image, radii: Corners::default(), opacity, data: Arc::clone(&mask) });
        }
    }

    fn draw() {
        let (color, _, at, opacity) = CASE.get();
        for row in 0..15 {
            for column in 0..15 {
                let shade = (row * 53 + column * 97) as u32;
                loom_quad(column as f32 * 12., row as f32 * 12., 12., 12., 0., 0., 0., 0., (shade * 0x1234567) << 8 | 0xff, 0., 0);
            }
        }
        let fill = made(32, |_, _| color);
        for (x, y, w, h) in [(10.5, 8., 150., 40.), (12., 56.25, 90., 34.), (40., 110., 120., 60.)] {
            let y = y + at;
            assert!(loom_group_begin(x - 1., y - 1., w + 2., h + 2., false));
            super::super::image(media::Draw::whole(rect(x - 1., y - 1., w + 2., h + 2.), Arc::clone(&fill)));
            loom_group_next();
            part(x, y, w, h, opacity);
            assert!(loom_group_end(0, 1.));
        }
        MADE.with_borrow_mut(|made| made.push(fill));
    }

    #[test]
    fn an_inked_mask_looks_like_a_group() {
        let mut report = Vec::new();
        for scale in [1., 1.25, 1.5, 2., 2.625, 3.] {
            for color in [[255, 255, 255, 255], [222, 255, 238, 255], [40, 33, 24, 255], [241, 158, 62, 255], [0, 0, 0, 255]] {
                for (at, opacity) in [(0., 1.), (0.37, 1.), (0., 0.6)] {
                    let mut shots = [true, false].map(|inks| {
                        CASE.set((color, inks, at, opacity));
                        INKS.set(inks);
                        shot_at(&format!("ink-{inks}"), 180., scale, draw)
                    });
                    let [inked, grouped] = &mut shots;
                    let gaps: Vec<_> = inked.pixels().zip(grouped.pixels()).map(|(a, b)| a.0.iter().zip(b.0).map(|(a, b)| a.abs_diff(b)).max().unwrap()).filter(|gap| *gap > 0).collect();
                    report.push(format!("{scale} {color:?} at {at} opacity {opacity}: {} differ, most {}", gaps.len(), gaps.iter().max().unwrap_or(&0)));
                }
            }
        }
        INKS.set(true);
        println!("{}", report.join("\n"));
    }
}

#[cfg(test)]
thread_local! {
    static INKS: std::cell::Cell<bool> = const { std::cell::Cell::new(true) };
}
