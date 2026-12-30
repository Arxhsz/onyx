//! The orb of the voice mode and of the big loading screens: dots in space that melt from one shape into the next.
//! The same shapes as on the web (orb.js) and in the iPhone and Mac apps (Orb.swift). Change them together.
use crate::look::tint;
use eframe::egui::{Color32, Mesh, Pos2, Rect, Ui, Vec2, pos2, vec2};
use std::f32::consts::TAU;

#[derive(Clone, Copy, PartialEq)]
pub enum Shape {
    Gather,
    Listen,
    Think,
    Speak,
}

const SHAPES: [Shape; 4] = [Shape::Gather, Shape::Listen, Shape::Think, Shape::Speak];

/// Where a dot is, from -1 to 1 in three directions, and how bright it is. `loud` runs from 0 to 1.
fn speck(shape: Shape, i: usize, all: usize, t: f32, loud: f32) -> [f32; 4] {
    let turn = |a: &mut f32, b: &mut f32, angle: f32| {
        let (s, c) = angle.sin_cos();
        (*a, *b) = (*a * c - *b * s, *a * s + *b * c);
    };
    let n = i as f32;
    let share = (n + 0.5) / all as f32;
    let (one, two) = ((n * 0.618_034).fract() - 0.5, (n * 0.754_878).fract() - 0.5);
    match shape {
        // a small galaxy
        Shape::Gather => {
            let far = share.sqrt();
            let a = far * 5.2 + (i % 3) as f32 * TAU / 3. + one * 0.9 - t * (2.1 - far);
            let (mut x, mut y, mut z) = (a.cos() * far * 0.98, a.sin() * far * 0.98, two * 0.26 * (1. - far));
            turn(&mut y, &mut z, 1.02 + 0.16 * (t * 0.6).sin());
            turn(&mut x, &mut y, -0.32);
            [x, y, z, 0.35 + 0.65 * (1. - far)]
        }
        // a ball of dots in which every belt turns at its own speed, with waves of light running through it
        Shape::Think => {
            let h = 1. - 2. * share;
            let flat = (1. - h * h).sqrt();
            let a = n * 2.399_963 + t * 0.55 + 0.9 * (h * 2.4 + t * 0.7).sin();
            let wave = (h * 5. - t * 2.1 + 1.6 * (a * 2. + t * 0.8).sin()).sin();
            let far = 0.8 * (1. + 0.09 * wave + 0.05 * (a * 3. - t * 1.3).sin() * flat);
            let (mut x, mut y, mut z) = (a.cos() * flat * far, h * far, a.sin() * flat * far);
            turn(&mut x, &mut y, 0.38 + 0.2 * (t * 0.35).sin());
            turn(&mut y, &mut z, 0.3 * (t * 0.27).sin());
            [x, y, z, 0.24 + 0.76 * (0.5 + 0.5 * wave).powi(3)]
        }
        Shape::Listen | Shape::Speak => {
            let h = 1. - 2. * share;
            let flat = (1. - h * h).sqrt();
            let a = n * 2.399_963;
            let (mut x, y, mut z) = (a.cos() * flat, h, a.sin() * flat);
            let (far, light) = if shape == Shape::Listen {
                // a ball that swells where the sound goes through it
                turn(&mut x, &mut z, t * 0.35);
                let swell = (2.9 * x + 1.7 * t).sin() * (2.6 * y - 1.3 * t).sin() + 0.5 * (3.7 * z + 2.3 * t).sin();
                (0.74 * (1. + 0.05 * swell + loud * 0.42 * (swell + 0.3).max(0.)), 0.62 + 0.38 * swell.clamp(0., 1.) * (0.35 + loud))
            } else {
                // rings of sound run over it from the front
                turn(&mut x, &mut z, -t * 0.5);
                let wave = (7. * (z * 0.94 + y * 0.34).clamp(-1., 1.).acos() - 9. * t).sin();
                (0.77 * (1. + (0.025 + 0.2 * loud) * wave), 0.5 + 0.5 * (0.5 + 0.5 * wave) * (0.4 + 0.6 * loud))
            };
            [x * far, y * far, z * far, light.min(1.)]
        }
    }
}

/// How far the shapes have melted.
pub struct Orb {
    weights: [f32; 4],
    time: f32,
    loud: f32,
}

impl Default for Orb {
    fn default() -> Self {
        Orb { weights: [1., 0., 0., 0.], time: crate::mark::random(200) as f32 / 10., loud: 0. }
    }
}

impl Orb {
    /// Without a shape it is a loading sign and goes through them by itself. `size` is the whole width.
    pub fn show(&mut self, ui: &Ui, center: Pos2, size: f32, color: Color32, shape: Option<Shape>, want: f32) {
        if !ui.is_rect_visible(Rect::from_center_size(center, Vec2::splat(size))) {
            return;
        }
        ui.ctx().request_repaint(); // as smooth as the screen
        let step = ui.input(|i| i.stable_dt).min(0.05);
        self.time += step * if crate::win::calm() { 0.3 } else { 1. };
        self.loud += (want - self.loud) * (step * if want > self.loud { 18. } else { 7. }).min(1.);
        let goal = shape.unwrap_or([Shape::Gather, Shape::Think, Shape::Listen][(self.time / 3.2) as usize % 3]);
        for (w, s) in self.weights.iter_mut().zip(SHAPES) {
            *w += (if s == goal { 1. } else { 0. } - *w) * (step * 4.5).min(1.);
        }
        let mix: Vec<(Shape, f32)> = SHAPES.into_iter().zip(self.weights).filter(|m| m.1 > 0.004).collect();
        let all: f32 = mix.iter().map(|m| m.1).sum();
        let (t, loud, scale) = (self.time, self.loud, size * 0.36);
        let (count, thick) = if size < 80. { (150, 1.9) } else if size < 160. { (270, 1.35) } else { (900, 0.8) };

        // a soft light behind it: rings that get weaker
        let mut glow = Mesh::default();
        const ROUND: u32 = 40;
        glow.colored_vertex(center, tint(color, 0.13 + 0.16 * loud));
        for ring in 1..=6u32 {
            let far = ring as f32 / 6.;
            for n in 0..ROUND {
                glow.colored_vertex(center + Vec2::angled(TAU * n as f32 / ROUND as f32) * size / 2. * far, tint(color, (0.13 + 0.16 * loud) * (1. - far).powi(2)));
                let (a, b) = (1 + (ring - 1) * ROUND + n, 1 + (ring - 1) * ROUND + (n + 1) % ROUND);
                if ring == 1 {
                    glow.add_triangle(0, a, b);
                } else {
                    glow.add_triangle(a - ROUND, a, b);
                    glow.add_triangle(a - ROUND, b, b - ROUND);
                }
            }
        }
        ui.painter().add(glow);

        for i in 0..count {
            let mut p = [0f32; 4];
            for &(shape, share) in &mix {
                let one = speck(shape, i, count, t, loud);
                for (sum, v) in p.iter_mut().zip(one) {
                    *sum += v * share / all;
                }
            }
            let near = 2.6 / (2.6 - p[2]);
            let depth = (0.5 + p[2] * 0.55).clamp(0., 1.);
            let r = scale * (0.0085 + 0.0125 * depth) * near * (0.8 + 0.4 * p[3]) * thick;
            ui.painter().circle_filled(pos2(center.x, center.y) + vec2(p[0], -p[1]) * scale * near, r, tint(color, (p[3] * (0.16 + 0.84 * depth)).clamp(0.05, 1.)));
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn no_dot_leaves_its_place() {
        for shape in SHAPES {
            for step in 0..200 {
                for i in 0..900 {
                    let [x, y, z, light] = speck(shape, i, 900, step as f32 * 0.17, 1.);
                    let near = 2.6 / (2.6 - z);
                    assert!((x * x + y * y).sqrt() * near * 0.36 < 0.62 && (0. ..=1.01).contains(&light), "{x} {y} {z} {light}");
                }
            }
        }
    }
}
