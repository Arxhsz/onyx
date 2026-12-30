//! Replies as formatted text: headings, lists, quotes, tables and code, all selectable.
use crate::{icons, look::*, tidy};
use eframe::egui::{self, Color32, RichText, Sense, Stroke, TextFormat, Ui, text::LayoutJob, vec2};

#[derive(Clone)]
pub enum Block {
    Text(String),
    Heading(String),
    Quote(String),
    Bullet { indent: usize, mark: String, text: String },
    Code { language: String, text: String },
    Table(Vec<Vec<String>>),
    Rule,
}

fn bullet(line: &str) -> Option<(usize, String, String)> {
    let bare = line.trim_start();
    let indent = (line[..line.len() - bare.len()].chars().map(|c| if c == '\t' { 4 } else { 1 }).sum::<usize>() / 2).min(4);
    for mark in ["- ", "* ", "+ ", "• "] {
        if let Some(rest) = bare.strip_prefix(mark) {
            let rest = rest.trim_start();
            // a task: its box takes the place of the point
            for (sign, shown) in [("[ ]", "☐"), ("[x]", "☑"), ("[X]", "☑")] {
                if let Some(words) = rest.strip_prefix(sign).filter(|w| w.is_empty() || w.starts_with(' ')) {
                    return Some((indent, shown.into(), words.trim_start().into()));
                }
            }
            return Some((indent, "•".into(), rest.into()));
        }
    }
    let digits = bare.bytes().take_while(u8::is_ascii_digit).count();
    let rest = &bare[digits..];
    if (1..=4).contains(&digits) && (rest.starts_with(". ") || rest.starts_with(") ")) {
        return Some((indent, format!("{}.", &bare[..digits]), rest[2..].trim_start().into()));
    }
    None
}

/// The cells of a table's row; a line inside code or after a backslash does not divide them.
fn cells(line: &str) -> Vec<String> {
    let bare = line.trim();
    let bare = bare.strip_prefix('|').unwrap_or(bare);
    let (mut out, mut cell, mut code, mut last) = (vec![], String::new(), false, ' ');
    for c in bare.chars() {
        if c == '|' && last == '\\' {
            cell.pop();
            cell.push('|');
        } else if c == '|' && !code {
            out.push(std::mem::take(&mut cell).trim().to_owned());
        } else {
            code ^= c == '`';
            cell.push(c);
        }
        last = c;
    }
    if !cell.trim().is_empty() {
        out.push(cell.trim().to_owned());
    }
    out
}

/// The line of dashes under a table's first row.
fn ruled(line: &str) -> bool {
    let bare = line.trim();
    bare.contains('|') && bare.contains('-') && bare.chars().all(|c| "|-: ".contains(c))
}

pub fn parse(source: &str) -> Vec<Block> {
    read(&tidy::tidy(source))
}

fn read(source: &str) -> Vec<Block> {
    let mut out = Vec::new();
    let mut text: Vec<&str> = Vec::new();
    let flush = |text: &mut Vec<&str>, out: &mut Vec<Block>| {
        if !text.is_empty() {
            out.push(Block::Text(text.join("\n")));
            text.clear();
        }
    };
    let lines: Vec<&str> = source.lines().collect();
    let mut i = 0;
    while i < lines.len() {
        let (line, bare) = (lines[i], lines[i].trim());
        if let Some((sign, many, words)) = tidy::fence(line) {
            flush(&mut text, &mut out);
            let start = i + 1;
            i = start;
            while i < lines.len() && !tidy::fence(lines[i]).is_some_and(|f| f.0 == sign && f.1 >= many && f.2.is_empty()) {
                i += 1;
            }
            // code inside a list is moved in; that is no part of it
            let deep = line.len() - line.trim_start().len();
            let code: Vec<&str> = lines[start.min(lines.len())..i].iter().map(|l| &l[l.bytes().take(deep).take_while(|b| *b == b' ').count()..]).collect();
            out.push(Block::Code { language: words.split([' ', '{', ',']).next().unwrap_or_default().into(), text: code.join("\n") });
        } else if bare.starts_with('#') && bare.trim_start_matches('#').starts_with(' ') {
            flush(&mut text, &mut out);
            out.push(Block::Heading(bare.trim_matches('#').trim().into()));
        } else if bare.len() >= 3 && !text.is_empty() && bare.chars().all(|c| c == '=') {
            out.push(Block::Heading(text.join(" ")));
            text.clear();
        } else if bare.len() >= 3 && ["-", "*", "_"].iter().any(|c| bare.replace(' ', "").replace(c, "").is_empty()) {
            flush(&mut text, &mut out);
            out.push(Block::Rule);
        } else if let Some((indent, mark, words)) = bullet(line) {
            flush(&mut text, &mut out);
            out.push(Block::Bullet { indent, mark, text: words });
        } else if bare.contains('|') && lines.get(i + 1).is_some_and(|n| ruled(n)) {
            flush(&mut text, &mut out);
            let mut rows = vec![cells(line)];
            i += 2;
            while i < lines.len() && lines[i].contains('|') {
                let mut row = cells(lines[i]);
                row.resize(rows[0].len().max(row.len()), String::new());
                rows.push(row);
                i += 1;
            }
            out.push(Block::Table(rows));
            continue;
        } else if bare.starts_with('>') {
            flush(&mut text, &mut out);
            let mut quote = vec![];
            while i < lines.len() && lines[i].trim_start().starts_with('>') {
                let words = lines[i].trim_start().trim_start_matches(['>', ' ']);
                let note = words.trim().strip_prefix("[!").and_then(|w| w.strip_suffix(']'));
                quote.push(match (note, bullet(words)) {
                    (Some(n), _) => format!("**{}{}**", n.get(..1).unwrap_or_default().to_uppercase(), n.get(1..).unwrap_or_default().to_lowercase()),
                    (_, Some((_, mark, words))) => format!("{mark} {words}"),
                    _ => words.trim_start_matches('#').trim().to_owned(),
                });
                i += 1;
            }
            out.push(Block::Quote(quote.join("\n").trim().into()));
            continue;
        } else if bare.is_empty() {
            flush(&mut text, &mut out);
        } else if text.is_empty()
            && line.starts_with("  ")
            && let Some(Block::Bullet { text: point, .. }) = out.last_mut()
        {
            point.push('\n'); // a point goes on in the next line
            point.push_str(bare);
        } else {
            text.push(line);
        }
        i += 1;
    }
    flush(&mut text, &mut out);
    out
}

/// Bold, italic, code and links. Links come back as character ranges, so clicks can be matched to them.
fn inline(source: &str, size: f32, heavy: bool, color: Color32, accent: Color32) -> (LayoutJob, Vec<(usize, usize, String)>) {
    let mut job = LayoutJob::default();
    let (mut links, mut count) = (Vec::new(), 0usize);
    let (mut strong, mut slanted, struck) = (heavy, false, std::cell::Cell::new(false));
    let mut plain = String::new();
    let mut gap = 0.; // room for the box around code
    let format = |strong: bool, slanted: bool| TextFormat { font_id: if strong { bold(size) } else { font(size) }, color, italics: slanted, strikethrough: if struck.get() { Stroke::new(1., color) } else { Stroke::NONE }, line_height: Some(size * 1.55), ..Default::default() };
    macro_rules! put {
        ($words:expr, $format:expr) => {{
            let words: &str = $words;
            count += words.chars().count();
            job.append(words, std::mem::take(&mut gap), $format);
        }};
    }
    let chars: Vec<char> = source.chars().collect();
    let find = |from: usize, what: &str| -> Option<usize> {
        let want: Vec<char> = what.chars().collect();
        (from..chars.len().saturating_sub(want.len() - 1)).find(|&k| chars[k..k + want.len()] == want[..])
    };
    // a_name_like_this keeps its lines: they count only at the edge of a word
    let word = |k: usize| chars.get(k).is_some_and(|c| c.is_alphanumeric());
    let space = |k: usize| chars.get(k).is_none_or(|c| c.is_whitespace());
    let opens = |k: usize, n: usize| (k == 0 || !word(k - 1)) && !space(k + n);
    let ends = |k: usize, n: usize| k > 0 && !space(k - 1) && !word(k + n);
    let mut i = 0;
    while i < chars.len() {
        let c = chars[i];
        let next = chars.get(i + 1).copied().unwrap_or(' ');
        if c == '\\' && next.is_ascii_punctuation() {
            plain.push(next);
            i += 2;
        } else if c == '`' && next == '`' && let Some(end) = find(i + 2, "``") {
            // code that holds a backtick itself
            put!(&std::mem::take(&mut plain), format(strong, slanted));
            let words: String = chars[i + 2..end].iter().collect();
            put!(words.trim(), TextFormat { font_id: mono(size * 0.9), color, background: RAISED, expand_bg: 2., line_height: Some(size * 1.55), ..Default::default() });
            i = end + 2;
        } else if c == '~' && next == '~' && (struck.get() || find(i + 2, "~~").is_some()) {
            put!(&std::mem::take(&mut plain), format(strong, slanted));
            struck.set(!struck.get());
            i += 2;
        } else if c == '_' && next == '_' && (if strong != heavy { ends(i, 2) } else { opens(i, 2) && find(i + 3, "__").is_some() }) {
            put!(&std::mem::take(&mut plain), format(strong, slanted));
            strong = !strong;
            i += 2;
        } else if c == '_' && (if slanted { ends(i, 1) } else { opens(i, 1) && (i + 2..chars.len()).any(|k| chars[k] == '_' && ends(k, 1)) }) {
            put!(&std::mem::take(&mut plain), format(strong, slanted));
            slanted = !slanted;
            i += 1;
        } else if c == '`' && let Some(end) = find(i + 1, "`") {
            put!(&std::mem::take(&mut plain), format(strong, slanted));
            let words: String = chars[i + 1..end].iter().collect();
            gap = if count == 0 { 0. } else { 2.5 };
            put!(&words, TextFormat { font_id: mono(size * 0.9), color, background: RAISED, expand_bg: 2., line_height: Some(size * 1.55), ..Default::default() });
            gap = 2.5;
            i = end + 1;
        } else if c == '*' && next == '*' && (strong != heavy || find(i + 2, "**").is_some()) {
            put!(&std::mem::take(&mut plain), format(strong, slanted));
            strong = !strong;
            i += 2;
        } else if c == '*' && (slanted || (!next.is_whitespace() && find(i + 1, "*").is_some())) {
            put!(&std::mem::take(&mut plain), format(strong, slanted));
            slanted = !slanted;
            i += 1;
        } else if c == '[' && let Some(middle) = find(i, "](") && let Some(end) = find(middle, ")") && !chars[i..middle].contains(&'\n') {
            put!(&std::mem::take(&mut plain), format(strong, slanted));
            let words: String = chars[i + 1..middle].iter().collect();
            let url: String = chars[middle + 2..end].iter().collect();
            links.push((count, count + words.chars().count(), url.split_whitespace().next().unwrap_or_default().to_owned()));
            put!(&words, TextFormat { underline: Stroke::new(1., accent), color: accent, ..format(strong, slanted) });
            i = end + 1;
        } else if c == 'h' && (chars[i..].starts_with(&['h', 't', 't', 'p', ':', '/', '/']) || chars[i..].starts_with(&['h', 't', 't', 'p', 's', ':', '/', '/'])) {
            put!(&std::mem::take(&mut plain), format(strong, slanted));
            let mut end = i;
            while end < chars.len() && !chars[end].is_whitespace() && !"<>\"')".contains(chars[end]) {
                end += 1;
            }
            while end > i && ".,;:!?*".contains(chars[end - 1]) {
                end -= 1;
            }
            let url: String = chars[i..end].iter().collect();
            links.push((count, count + end - i, url.clone()));
            put!(&url, TextFormat { underline: Stroke::new(1., accent), color: accent, ..format(strong, slanted) });
            i = end;
        } else {
            plain.push(c);
            i += 1;
        }
    }
    job.append(&plain, gap, format(strong, slanted));
    (job, links)
}

fn words(ui: &mut Ui, source: &str, size: f32, heavy: bool, color: Color32, accent: Color32) {
    let (mut job, links) = inline(source, size, heavy, color, accent);
    job.wrap.max_width = ui.available_width();
    let galley = ui.painter().layout_job(job);
    let r = ui.add(egui::Label::new(galley.clone()).selectable(true).sense(Sense::click()));
    if links.is_empty() {
        return;
    }
    let over = r.hover_pos().and_then(|p| {
        let at = usize::from(galley.cursor_from_pos(p - r.rect.min).index);
        links.iter().find(|(a, b, _)| (*a..*b).contains(&at))
    });
    if let Some((_, _, url)) = over {
        ui.ctx().set_cursor_icon(egui::CursorIcon::PointingHand);
        let web = url.starts_with("https://") || url.starts_with("http://"); // nothing else may be opened from a reply
        if r.clicked() && web {
            ui.ctx().open_url(egui::OpenUrl::new_tab(url));
        }
        r.on_hover_text_at_pointer(url);
    }
}

/// Draws the blocks. `tall` keeps their heights, so that in a very long reply only the part on screen is laid out.
pub fn show(ui: &mut Ui, blocks: &[Block], tall: &mut Vec<f32>, accent: Color32) {
    ui.spacing_mut().item_spacing.y = 11.;
    // text is only ever added at the end while a reply comes in, so the earlier heights still hold
    tall.truncate(blocks.len().saturating_sub(2));
    for (n, block) in blocks.iter().enumerate() {
        let place = egui::Rect::from_min_size(ui.cursor().min, vec2(1., tall.get(n).copied().unwrap_or(0.)));
        if n < tall.len() && !ui.clip_rect().y_range().expand(100.).intersects(place.y_range()) {
            ui.allocate_space(place.size());
        } else {
            let r = ui.scope_builder(egui::UiBuilder::new().id_salt(n), |ui| draw(ui, n, block, accent)).response;
            if n < tall.len() { tall[n] = r.rect.height() } else { tall.push(r.rect.height()) }
        }
        // the points of a list stand closer together
        if matches!((block, blocks.get(n + 1)), (Block::Bullet { .. }, Some(Block::Bullet { .. }))) {
            ui.add_space(-5.);
        }
    }
}

fn draw(ui: &mut Ui, n: usize, block: &Block, accent: Color32) {
    {
        match block {
            Block::Text(t) => words(ui, t, 15., false, TEXT, accent),
            Block::Heading(t) => {
                ui.add_space(4.);
                words(ui, t, 17.5, true, TEXT, accent);
            }
            Block::Quote(t) => {
                let r = ui.horizontal_top(|ui| {
                    ui.add_space(14.);
                    ui.vertical(|ui| words(ui, t, 15., false, DIM, accent));
                });
                ui.painter().rect_filled(egui::Rect::from_min_size(r.response.rect.min, vec2(3., r.response.rect.height())), 2, LINE);
            }
            Block::Bullet { indent, mark, text } => {
                ui.scope(|ui| {
                    ui.spacing_mut().item_spacing.y = 4.;
                    ui.horizontal_top(|ui| {
                        ui.spacing_mut().item_spacing.x = 0.;
                        ui.add_space(4. + 20. * *indent as f32);
                        let g = ui.painter().layout_no_wrap(mark.clone(), font(15.), DIM);
                        let (rect, _) = ui.allocate_exact_size(vec2(22_f32.max(g.size().x + 8.), 23.), Sense::hover());
                        ui.painter().galley(rect.min + vec2(0., 2.), g, DIM);
                        ui.vertical(|ui| words(ui, text, 15., false, TEXT, accent));
                    });
                });
            }
            Block::Rule => drop(ui.separator()),
            Block::Code { language, text } => code(ui, language, text, n),
            Block::Table(rows) => {
                egui::Frame::new().fill(SIDE).corner_radius(ROUND).inner_margin(12).show(ui, |ui| {
                    egui::ScrollArea::horizontal().id_salt(("table", n)).show(ui, |ui| {
                        egui::Grid::new(("grid", n)).spacing(vec2(24., 10.)).show(ui, |ui| {
                            for (y, row) in rows.iter().enumerate() {
                                for cell in row {
                                    let (job, _) = inline(cell, 14., y == 0, TEXT, accent);
                                    ui.add(egui::Label::new(job).extend());
                                }
                                ui.end_row();
                            }
                        });
                    });
                });
            }
        }
    }
}

pub fn code(ui: &mut Ui, language: &str, text: &str, salt: usize) {
    egui::Frame::new().fill(SIDE).corner_radius(ROUND).stroke(Stroke::new(1., LINE)).show(ui, |ui| {
        ui.set_width(ui.available_width());
        ui.spacing_mut().item_spacing.y = 0.;
        ui.horizontal(|ui| {
            ui.add_space(14.);
            ui.label(RichText::new(if language.is_empty() { "code" } else { language }).size(12.5).color(DIM));
            ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                ui.add_space(4.);
                copy_button(ui, text, salt);
                if ui.data(|d| d.get_temp::<bool>(crate::more::can_preview())).unwrap_or_default() && crate::more::can_show(language, text) && icon_button_in(ui, icons::PLAY, "Preview", 28., Color32::TRANSPARENT, DIM).clicked() {
                    ui.data_mut(|d| d.insert_temp(crate::more::wanted_preview(), (language.to_owned(), text.to_owned())));
                }
            });
        });
        ui.separator();
        egui::ScrollArea::horizontal().id_salt(("code", salt)).show(ui, |ui| {
            egui::Frame::new().inner_margin(14).show(ui, |ui| ui.add(egui::Label::new(RichText::new(text).font(mono(13.))).extend().selectable(true)));
        });
    });
}

/// Turns into a check mark for a moment.
pub fn copy_button(ui: &mut Ui, text: &str, salt: usize) {
    let id = ui.scope_id().with(("copied", salt));
    let now = ui.input(|i| i.time);
    let copied = ui.data(|d| d.get_temp::<f64>(id)).is_some_and(|t| now - t < 1.5);
    let r = icon_button_in(ui, if copied { icons::CHECK } else { icons::COPY }, if copied { "Copied" } else { "Copy" }, 28., Color32::TRANSPARENT, DIM);
    if r.clicked() {
        ui.ctx().copy_text(text.to_owned());
        ui.data_mut(|d| d.insert_temp(id, now));
        ui.ctx().request_repaint_after(std::time::Duration::from_millis(1600));
    }
}
