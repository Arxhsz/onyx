//! Things that move while Onyx works: eight little dots that melt from one dance into the next.
use crate::look::*;
use eframe::egui::{self, Color32, Pos2, Rect, Stroke, Ui, Vec2, pos2, vec2};
use std::{
    f32::consts::TAU,
    hash::{BuildHasher, Hasher},
    time::{Duration, Instant},
};

/// A new number each time; good enough for picking words and dances.
pub fn random(below: usize) -> usize {
    std::collections::hash_map::RandomState::new().build_hasher().finish() as usize % below.max(1)
}

/// A dot, or a facet when it has a length. Places run from -1 to 1.
#[derive(Clone, Copy)]
struct Dot {
    at: Vec2,
    half: Vec2,
    wide: f32,
    light: f32,
}

fn dot(at: Vec2, wide: f32, light: f32) -> Dot {
    Dot { at, half: Vec2::ZERO, wide, light }
}

fn facet(angle: f32, away: f32, light: f32) -> Dot {
    Dot { at: away * Vec2::angled(angle), half: 0.27 * Vec2::angled(angle + TAU / 4.), wide: 0.24, light }
}

/// Eight dots on a grid of nine places: each step one slides into the gap.
fn shuffle(t: f32) -> [Dot; 8] {
    let mut place = [0usize, 1, 2, 3, 5, 6, 7, 8];
    let (mut gap, mut last) = (4usize, 9usize);
    let step = 0.34;
    let steps = (t / step) as usize;
    let spot = |p: usize| vec2((p % 3) as f32 - 1., (p / 3) as f32 - 1.) * 0.68;
    let mut out = [dot(Vec2::ZERO, 0.36, 0.85); 8];
    for n in 0..=steps {
        let near: Vec<usize> = (0..9usize).filter(|&p| p != last && (p / 3).abs_diff(gap / 3) + (p % 3).abs_diff(gap % 3) == 1).collect();
        let from = near[(n * 7 + n / 3 + 1) % near.len()];
        let who = place.iter().position(|&p| p == from).unwrap_or(0);
        if n == steps {
            for (d, p) in out.iter_mut().zip(place) {
                d.at = spot(p);
            }
            let part = ease(((t / step).fract() * 1.3).min(1.));
            out[who].at = spot(from) + (spot(gap) - spot(from)) * part;
            out[who].light = 1.;
        }
        place[who] = gap;
        (last, gap) = (gap, from);
    }
    out
}

fn dance(which: usize, t: f32) -> [Dot; 8] {
    if which == 5 {
        return shuffle(t);
    }
    std::array::from_fn(|n| {
        let i = n as f32;
        let turn = TAU * i / 8.;
        match which {
            // orbit: they catch up with each other
            0 => dot(0.78 * Vec2::angled(t * 2.6 + turn * 0.75 + 0.8 * (t * 1.7 + i * 0.6).sin()), 0.3, 0.45 + 0.07 * i),
            // ring: the facets light up in turn
            1 => facet(turn, 0.76, trail(t / 1.1, n)),
            // wave
            2 => dot(vec2(-0.88 + 0.251 * i, 0.5 * (t * 5. - i * 0.75).sin()), 0.24, 0.65 + 0.35 * (t * 5. - i * 0.75).cos()),
            // bloom
            3 => {
                let out = 0.5 - 0.5 * (t * 2.7).cos();
                dot((0.14 + 0.7 * out) * Vec2::angled(turn + t * 0.6), 0.34 - 0.08 * out, 0.6 + 0.4 * out)
            }
            // snake along a figure of eight
            4 => {
                let u = t * 2.5 - i * 0.24;
                dot(vec2(0.88 * u.sin(), 0.5 * (2. * u).sin()), 0.36 - 0.025 * i, 1. - 0.09 * i)
            }
            // gem: turns and shimmers
            6 => {
                let angle = turn + t * 0.8;
                facet(angle, 0.76, 0.25 + 0.75 * (0.5 + 0.5 * (angle * 2. - t * 4.).sin()).powi(2))
            }
            // bounce
            _ => {
                let hop = (t * 3.4 - i * 0.36).sin().abs();
                dot(vec2(-0.88 + 0.251 * i, 0.55 - 0.95 * hop), 0.24, 0.6 + 0.4 * hop)
            }
        }
    })
}

/// How bright a facet is while the light runs around the ring.
fn trail(turns: f32, n: usize) -> f32 {
    let behind = (turns * 8. - n as f32).rem_euclid(8.) / 8.;
    0.14 + 0.86 * (1. - behind).powi(2)
}

fn paint(ui: &Ui, center: Pos2, size: f32, color: Color32, d: &Dot) {
    let (at, wide) = (center + d.at * size, d.wide * size);
    let color = tint(color, d.light);
    if d.half.length() * 2. < d.wide {
        ui.painter().circle_filled(at, wide / 2., color);
    } else {
        ui.painter().line_segment([at - d.half * size, at + d.half * size], Stroke::new(wide, color));
    }
}

pub struct Mark {
    now: (usize, Instant),
    was: (usize, Instant),
    lasts: f32,
    left: Option<Instant>, // when the reply ended
    word: (usize, Instant, f32),
}

impl Default for Mark {
    fn default() -> Self {
        let now = Instant::now();
        let first = (random(8), now);
        Mark { now: first, was: first, lasts: 4., left: None, word: (random(9999), now, 8.) }
    }
}

impl Mark {
    const MELT: f32 = 0.6;
    const LEAVE: f32 = 0.45;

    pub fn begin(&mut self) {
        *self = Mark::default();
    }
    pub fn end(&mut self) {
        self.left.get_or_insert_with(Instant::now);
    }
    pub fn leaving(&self) -> bool {
        self.left.is_some_and(|t| t.elapsed().as_secs_f32() < Self::LEAVE)
    }

    /// A random one of these words, a new one every 6 to 10 seconds.
    pub fn word<'a>(&mut self, words: &'a [String]) -> Option<&'a str> {
        if self.word.1.elapsed().as_secs_f32() > self.word.2 {
            let old = self.word.0 % words.len().max(1);
            self.word = (old + 1 + random(words.len().saturating_sub(1)), Instant::now(), 6. + random(400) as f32 / 100.);
        }
        words.get(self.word.0 % words.len().max(1)).map(String::as_str)
    }

    pub fn show(&mut self, ui: &Ui, center: Pos2, size: f32, color: Color32) {
        if !ui.is_rect_visible(Rect::from_center_size(center, Vec2::splat(size * 2.))) {
            return; // rests while nobody can see it
        }
        let gone = self.left.map_or(0., |t| (t.elapsed().as_secs_f32() / Self::LEAVE).min(1.));
        ui.ctx().request_repaint_after(Duration::from_millis(33));
        if crate::win::calm() {
            let t = (ui.input(|i| i.time) * 1.6).sin() as f32;
            for n in 0..8 {
                paint(ui, center, size, tint(color, 1. - gone), &facet(TAU * n as f32 / 8., 0.76, 0.6 + 0.3 * t));
            }
            return;
        }
        if self.now.1.elapsed().as_secs_f32() > self.lasts {
            self.was = self.now;
            self.now = ((self.now.0 + 1 + random(7)) % 8, Instant::now());
            self.lasts = 3. + random(300) as f32 / 100.;
        }
        let t = self.now.1.elapsed().as_secs_f32();
        let mut dots = dance(self.now.0, t);
        let part = (t / Self::MELT).min(1.);
        if part < 1. && self.was.1 != self.now.1 {
            let part = part * part * (3. - 2. * part);
            for (d, o) in dots.iter_mut().zip(dance(self.was.0, self.was.1.elapsed().as_secs_f32())) {
                d.at = o.at + (d.at - o.at) * part;
                d.half = o.half + (d.half - o.half) * part;
                d.wide = o.wide + (d.wide - o.wide) * part;
                d.light = o.light + (d.light - o.light) * part;
            }
        }
        for d in &mut dots {
            (d.at, d.half) = (d.at * (1. - ease(gone)), d.half * (1. - ease(gone)));
            paint(ui, center, size, tint(color, 1. - gone * gone), d);
        }
    }
}

/// Onyx's own waiting sign: the ring from its icon, with a light running around it.
pub fn spinner(ui: &Ui, center: Pos2, radius: f32, color: Color32) {
    if !ui.is_rect_visible(Rect::from_center_size(center, Vec2::splat(radius * 2.4))) {
        return;
    }
    let t = ui.input(|i| i.time);
    for n in 0..8 {
        let light = if crate::win::calm() { 0.6 + 0.3 * (t * 1.6).sin() as f32 } else { trail((t / 1.1).fract() as f32, n) };
        let mut d = facet(TAU * n as f32 / 8., 1., light);
        (d.half, d.wide) = (d.half * 1.18, 0.3);
        paint(ui, center, radius, color, &d);
    }
    ui.ctx().request_repaint_after(Duration::from_millis(50));
}

/// Words with a soft light passing over them. Returns how wide they are.
pub fn shimmer(ui: &Ui, left: Pos2, words: &str) -> f32 {
    let t = if crate::win::calm() { 0.5 } else { (ui.input(|i| i.time) / 1.9).fract() as f32 };
    let count = words.chars().count() as f32;
    let mut job = egui::text::LayoutJob::default();
    for (n, c) in words.chars().enumerate() {
        let away = (n as f32 - (t * 1.7 - 0.35) * count) / 3.5;
        let color = DIM.lerp_to_gamma(TEXT, (-away * away).exp());
        job.append(c.encode_utf8(&mut [0; 4]), 0., egui::TextFormat::simple(font(14.), color));
    }
    let g = ui.painter().layout_job(job);
    let size = g.size();
    ui.painter().galley(pos2(left.x, left.y - size.y / 2.), g, TEXT);
    size.x
}

/// The empty page: a greeting that types itself, then three ideas that fade in. All of it comes from the PC.
pub struct Welcome {
    greeting: String,
    ideas: Vec<String>,
    born: Instant,
    letters: Vec<f32>, // when each letter appears
}

impl Welcome {
    /// The name is filled in here, so that it is never sent for making greetings.
    pub fn new(greetings: &[String], ideas: &[String], name: &str) -> Option<Self> {
        let fits: Vec<&String> = greetings.iter().filter(|g| !name.is_empty() || !g.contains("{name}")).collect();
        let greeting = fits.get(random(fits.len()))?.replace("{name}", name);
        let mut rest = ideas.to_vec();
        let ideas = (0..rest.len().min(3)).map(|_| rest.swap_remove(random(rest.len()))).collect();
        let mut at = 0.25;
        let mut next = |_| {
            at += 0.02 + random(30) as f32 / 1000.;
            at
        };
        let letters = greeting.chars().map(&mut next).collect();
        Some(Welcome { greeting, ideas, born: Instant::now(), letters })
    }

    /// Returns the idea that was clicked.
    pub fn show(&self, ui: &mut Ui) -> Option<String> {
        let all = ui.max_rect();
        let t = if crate::win::calm() { 99. } else { self.born.elapsed().as_secs_f32() };
        let mut big = 27.;
        let mut g = ui.painter().layout_no_wrap(self.greeting.clone(), bold(big), TEXT);
        if g.size().x > all.width() - 40. {
            big = (big * (all.width() - 40.) / g.size().x).max(15.);
            g = ui.painter().layout_no_wrap(self.greeting.clone(), bold(big), TEXT);
        }
        let start = pos2(all.center().x - g.size().x / 2., all.top() + all.height() * 0.4 - g.size().y / 2.);
        let done = self.letters.last().copied().unwrap_or(0.);
        let shown = self.letters.iter().filter(|&&at| at <= t).count();
        if t < done {
            g = ui.painter().layout_no_wrap(self.greeting.chars().take(shown).collect(), bold(big), TEXT);
        }
        let end = start.x + if shown == 0 { 0. } else { g.size().x };
        ui.painter().galley(start, g, TEXT);
        let cursor = 1. - ((t - done - 0.35) / 0.4).clamp(0., 1.);
        if cursor > 0. {
            let bar = Rect::from_min_size(pos2(end + 3., start.y + big * 0.16), vec2(2.5, big * 1.05));
            ui.painter().rect_filled(bar, 1, tint(TEXT, 0.9 * cursor));
        }
        let ideas: Vec<&str> = self.ideas.iter().map(String::as_str).collect();
        let picked = crate::chat::idea_rows(ui, all, &ideas, |n| ease(((t - done - 0.25 - 0.16 * n as f32) / 0.35).clamp(0., 1.)));
        if t < done + 1.2 {
            ui.ctx().request_repaint_after(Duration::from_millis(16));
        }
        picked
    }
}
