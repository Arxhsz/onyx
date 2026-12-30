//! Speech to text on this device, live while you speak. whisper.cpp and a small model lie next to the app
//! and run only while they are needed, on the processor.
use std::{
    collections::VecDeque,
    os::windows::process::CommandExt,
    path::{Path, PathBuf},
    process::Command,
    sync::{
        Arc, Mutex,
        atomic::{AtomicU8, Ordering::SeqCst},
        mpsc,
    },
    thread,
    time::{Duration, Instant},
};
use windows_sys::Win32::Media::{
    Audio::{
        CALLBACK_NULL, HWAVEIN, WAVE_FORMAT_PCM, WAVE_MAPPER, WAVEFORMATEX, WAVEHDR, WHDR_DONE, waveInAddBuffer, waveInClose, waveInOpen,
        waveInPrepareHeader, waveInReset, waveInStart, waveInUnprepareHeader,
    },
};

const NO_WINDOW: u32 = 0x0800_0000;
const BELOW_NORMAL: u32 = 0x0000_4000;
const RATE: usize = 16_000;
const RUN: u8 = 0;
const FINISH: u8 = 1;
const CANCEL: u8 = 2;
pub const BARS: usize = 64;
const HEARD: usize = 100; // five seconds of loudness, to notice a pause

#[derive(Default)]
struct Shared {
    samples: Mutex<Vec<i16>>,
    levels: Mutex<VecDeque<f32>>,
    text: Mutex<String>,
    state: AtomicU8,
}

/// One recording: from the click on the microphone until its text is in the message box.
pub struct Session {
    shared: Arc<Shared>,
    started: Instant,
    pub finishing: bool,
}

impl Session {
    pub fn start(changed: impl Fn() + Send + 'static, done: impl FnOnce(Result<String, String>) + Send + 'static) -> Result<Self, String> {
        let folder = folder().ok_or("Speech to text is missing: the 'speech' folder has to be next to Onyx.exe.")?;
        let shared = Arc::new(Shared::default());
        let (tell, opened) = mpsc::channel();
        let ears = shared.clone();
        thread::spawn(move || listen(&ears, tell));
        opened.recv().unwrap_or(Err(()))
            .map_err(|_| "No microphone could be opened. Check Windows Settings, Privacy & security, Microphone.")?;
        let mind = shared.clone();
        thread::spawn(move || {
            if let Some(result) = write_down(&folder, &mind, changed) {
                done(result);
            }
        });
        Ok(Session { shared, started: Instant::now(), finishing: false })
    }

    pub fn seconds(&self) -> u64 {
        self.shared.samples.lock().unwrap().len() as u64 / RATE as u64
    }
    pub fn text(&self) -> String {
        self.shared.text.lock().unwrap().clone()
    }
    /// The newest loudness values, 0 to 1, oldest first.
    pub fn levels(&self) -> Vec<f32> {
        let all = self.shared.levels.lock().unwrap();
        all.iter().skip(all.len().saturating_sub(BARS)).copied().collect()
    }
    /// So many seconds without a word. A breath in the middle of a sentence is shorter than that.
    pub fn still(&self, seconds: f32) -> bool {
        let levels: Vec<f32> = self.shared.levels.lock().unwrap().iter().copied().collect();
        let (n, loudest) = ((seconds * 20.) as usize, |l: &[f32]| l.iter().copied().fold(0., f32::max));
        levels.len() > n && loudest(&levels[levels.len() - n..]) < 0.25_f32.max(loudest(&levels) * 0.4)
    }
    pub fn age(&self) -> f32 {
        self.started.elapsed().as_secs_f32()
    }
    pub fn finish(&mut self) {
        self.finishing = true;
        self.shared.state.store(FINISH, SeqCst);
    }
}

impl Drop for Session {
    fn drop(&mut self) {
        // a finished session is dropped after its text came; any other is cancelled
        let _ = self.shared.state.compare_exchange(RUN, CANCEL, SeqCst, SeqCst);
        if !self.finishing {
            self.shared.state.store(CANCEL, SeqCst);
        }
    }
}

fn folder() -> Option<PathBuf> {
    let beside = std::env::current_exe().ok()?.parent()?.join("speech");
    beside.join("whisper-cli.exe").is_file().then_some(beside)
}

fn add(shared: &Shared, new: &[i16]) {
    shared.samples.lock().unwrap().extend_from_slice(new);
    let mut levels = shared.levels.lock().unwrap();
    for part in new.chunks(RATE / 20) {
        let power = part.iter().map(|s| (*s as f32 / 32768.).powi(2)).sum::<f32>() / part.len().max(1) as f32;
        // quiet speech should still move the bars
        levels.push_back(((power.sqrt().max(1e-5).log10() * 20. + 52.) / 40.).clamp(0., 1.));
        if levels.len() > HEARD {
            levels.pop_front();
        }
    }
}

fn listen(shared: &Shared, opened: mpsc::Sender<Result<(), ()>>) {
    #[cfg(feature = "drive")] // tests play a file instead of using the microphone
    if let Some(file) = std::env::var_os("ONYX_WAV") {
        let data = std::fs::read(file).expect("test sound");
        let samples: Vec<i16> = data[44..].chunks_exact(2).map(|b| i16::from_le_bytes([b[0], b[1]])).collect();
        let _ = opened.send(Ok(()));
        for part in samples.chunks(RATE / 20) {
            if shared.state.load(SeqCst) != RUN {
                return;
            }
            add(shared, part);
            thread::sleep(Duration::from_millis(50));
        }
        return;
    }
    let format = WAVEFORMATEX {
        wFormatTag: WAVE_FORMAT_PCM as u16,
        nChannels: 1,
        nSamplesPerSec: RATE as u32,
        nAvgBytesPerSec: RATE as u32 * 2,
        nBlockAlign: 2,
        wBitsPerSample: 16,
        cbSize: 0,
    };
    let size = size_of::<WAVEHDR>() as u32;
    unsafe {
        let mut wave: HWAVEIN = std::mem::zeroed();
        if waveInOpen(&mut wave, WAVE_MAPPER, &format, 0, 0, CALLBACK_NULL) != 0 {
            let _ = opened.send(Err(()));
            return;
        }
        // a second of buffers, so a busy PC loses nothing; they stay in place until the device is closed
        let mut sound = vec![vec![0i16; RATE / 20]; 20];
        let mut heads: Vec<WAVEHDR> = sound
            .iter_mut()
            .map(|b| WAVEHDR { lpData: b.as_mut_ptr() as *mut _, dwBufferLength: (b.len() * 2) as u32, ..std::mem::zeroed() })
            .collect();
        for head in &mut heads {
            waveInPrepareHeader(wave, head, size);
            waveInAddBuffer(wave, head, size);
        }
        let started = waveInStart(wave) == 0;
        let _ = opened.send(if started { Ok(()) } else { Err(()) });
        let mut next = 0;
        while started && shared.state.load(SeqCst) == RUN {
            while (&raw const heads[next]).read_volatile().dwFlags & WHDR_DONE != 0 {
                add(shared, &sound[next][..heads[next].dwBytesRecorded as usize / 2]);
                waveInAddBuffer(wave, &mut heads[next], size);
                next = (next + 1) % heads.len();
            }
            thread::sleep(Duration::from_millis(20));
        }
        waveInReset(wave);
        for head in &mut heads {
            waveInUnprepareHeader(wave, head, size);
        }
        waveInClose(wave);
    }
}

/// Reads the newest part again and again, so words appear while you speak. Every 20 seconds what is settled is kept.
fn write_down(folder: &Path, shared: &Shared, changed: impl Fn()) -> Option<Result<String, String>> {
    let (mut kept, mut from, mut seen) = (String::new(), 0, 0);
    let join = |a: &str, b: &str| if a.is_empty() || b.is_empty() { format!("{a}{b}") } else { format!("{a} {b}") };
    loop {
        let state = shared.state.load(SeqCst);
        if state == CANCEL {
            return None;
        }
        let all = shared.samples.lock().unwrap().len();
        if state == RUN && all < seen + RATE * 6 / 5 {
            thread::sleep(Duration::from_millis(60));
            continue;
        }
        if state == FINISH {
            thread::sleep(Duration::from_millis(40)); // the last buffer
        }
        let mut part = shared.samples.lock().unwrap()[from..].to_vec();
        seen = from + part.len();
        let settle = part.len() > RATE * 20;
        if settle {
            part.truncate(quiet_spot(&part));
        }
        let text = if part.len() < RATE / 4 || silent(&part) { Ok(String::new()) } else { transcribe(folder, &part) };
        match (text, state) {
            (Ok(text), _) => {
                let whole = join(&kept, &text);
                if shared.state.load(SeqCst) != CANCEL {
                    shared.text.lock().unwrap().clone_from(&whole);
                    changed();
                }
                if settle {
                    kept = whole;
                    from += part.len();
                    seen = from;
                } else if state == FINISH {
                    return Some(if whole.is_empty() { Err("No speech was heard.".into()) } else { Ok(whole) });
                }
            }
            (Err(problem), FINISH) => return Some(if kept.is_empty() { Err(problem) } else { Ok(kept) }),
            (Err(_), _) => {} // the next round tries again
        }
    }
}

fn silent(samples: &[i16]) -> bool {
    samples.chunks(RATE / 10).all(|c| c.iter().map(|s| s.unsigned_abs() as u64).sum::<u64>() / (c.len() as u64) < 60)
}

/// The quietest moment near the end, so no word is cut in half.
fn quiet_spot(samples: &[i16]) -> usize {
    let step = RATE / 5;
    let start = samples.len().saturating_sub(RATE * 5);
    (start..samples.len() - step)
        .step_by(step / 2)
        .min_by_key(|&at| samples[at..at + step].iter().map(|s| s.unsigned_abs() as u64).sum::<u64>())
        .map_or(samples.len(), |at| at + step / 2)
}

fn transcribe(folder: &Path, samples: &[i16]) -> Result<String, String> {
    let bytes = samples.len() as u32 * 2;
    let mut wav = Vec::with_capacity(bytes as usize + 44);
    wav.extend(b"RIFF");
    wav.extend((36 + bytes).to_le_bytes());
    wav.extend(b"WAVEfmt \x10\0\0\0\x01\0\x01\0");
    wav.extend((RATE as u32).to_le_bytes());
    wav.extend((RATE as u32 * 2).to_le_bytes());
    wav.extend(b"\x02\0\x10\0data");
    wav.extend(bytes.to_le_bytes());
    wav.extend(samples.iter().flat_map(|s| s.to_le_bytes()));
    static COUNT: AtomicU8 = AtomicU8::new(0);
    let file = std::env::temp_dir().join(format!("onyx-speech-{}-{}.wav", std::process::id(), COUNT.fetch_add(1, SeqCst)));
    std::fs::write(&file, wav).map_err(|e| e.to_string())?;
    let threads = thread::available_parallelism().map_or(4, |n| (n.get() / 2).clamp(2, 8));
    // looking only as far as there is sound makes short recordings several times faster
    let reach = ((samples.len() / RATE + 3) * 50).div_ceil(64) * 64;
    let out = Command::new(folder.join("whisper-cli.exe"))
        .current_dir(folder)
        .args(["-m", "model.bin", "-l", &crate::win::language(), "-nt", "-np", "-ng", "-nf", "-bs", "1", "-bo", "1", "-t", &threads.to_string()])
        .args(["-ac", &reach.clamp(256, 1500).to_string(), "-f"])
        .arg(&file)
        .creation_flags(NO_WINDOW | BELOW_NORMAL)
        .output();
    let _ = std::fs::remove_file(&file);
    let out = out.map_err(|e| format!("Speech to text did not start: {e}"))?;
    if !out.status.success() {
        return Err("Speech to text did not work this time.".into());
    }
    Ok(clean(&String::from_utf8_lossy(&out.stdout)))
}

/// Drops notes such as [BLANK_AUDIO] or (music).
fn clean(text: &str) -> String {
    let mut out = String::new();
    let mut inside = 0;
    for c in text.chars() {
        match c {
            '[' | '(' | '♪' if inside == 0 && c != '♪' => inside = 1,
            ']' | ')' if inside > 0 => inside = 0,
            _ if inside == 0 && c != '♪' => out.push(c),
            _ => {}
        }
    }
    unloop(&out)
}

/// The recognizer sometimes gets stuck and writes the same phrase again and again. What stands there three times in a row was said once.
pub fn unloop(text: &str) -> String {
    let words: Vec<&str> = text.split_whitespace().collect();
    let bare: Vec<String> = words.iter().map(|w| w.chars().filter(|c| c.is_alphanumeric()).flat_map(char::to_lowercase).collect()).collect();
    let (mut out, mut at) = (Vec::with_capacity(words.len()), 0);
    'next: while at < words.len() {
        for size in 1..=((words.len() - at) / 3).min(20) {
            let same = (at + size..words.len()).take_while(|&i| bare[i] == bare[i - size]).count();
            // "no no no" is something people say, "very very very good" as well
            if same >= size * if size < 3 { 4 } else { 2 } {
                out.extend(&words[at..at + size]);
                at += size + same;
                continue 'next;
            }
        }
        out.push(words[at]);
        at += 1;
    }
    out.join(" ")
}

#[cfg(test)]
mod tests {
    use super::unloop;

    #[test]
    fn a_stuck_recognizer_says_it_once() {
        let one = "Open up Firefox really quick";
        assert_eq!(unloop(&[one; 40].join(" ")), one);
        assert_eq!(unloop(&format!("Hey. {} Open up", [one; 5].join(" "))), format!("Hey. {one}"));
        assert_eq!(unloop(&["you"; 9].join(" ")), "you");
        for fine in ["no no no stop", "it was very very very good", "open Firefox and open YouTube", "again and again and again it fails", ""] {
            assert_eq!(unloop(fine), fine);
        }
    }
}
