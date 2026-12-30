//! Reads answers aloud, sentence by sentence. The voice is made by the PC's voice model; when that is not there, a voice of Windows speaks.
//! One thread fetches the sound ahead, another one plays it and knows how loud it is at any moment.
use std::{
    collections::VecDeque,
    sync::{
        Arc, Mutex,
        atomic::{AtomicU32, AtomicUsize, Ordering::SeqCst},
        mpsc,
    },
    time::Duration,
};
use windows::{
    Win32::{
        Media::{
            Audio::{
                CALLBACK_NULL, HWAVEOUT, WAVE_FORMAT_PCM, WAVE_MAPPER, WAVEFORMATEX, WAVEHDR, WHDR_DONE, waveOutClose, waveOutGetPosition, waveOutOpen, waveOutPrepareHeader, waveOutReset, waveOutUnprepareHeader,
                waveOutWrite,
            },
            MMTIME, MMSYSERR_NOERROR,
            Speech::{ISpVoice, SPF_ASYNC, SPF_IS_NOT_XML, SPF_PURGEBEFORESPEAK, SPRS_IS_SPEAKING, SPVOICESTATUS, SpVoice},
            TIME_SAMPLES,
        },
        System::Com::{CLSCTX_ALL, COINIT_MULTITHREADED, CoCreateInstance, CoInitializeEx},
    },
    core::{HSTRING, PCWSTR},
};

const RATE: u32 = 24000; // samples a second, as the PC sends them
const SLICE: usize = 480; // a fiftieth of a second

/// What the window sees.
#[derive(Default)]
struct Shared {
    round: AtomicUsize,   // goes up with every "be quiet"; what was asked before that is thrown away
    waiting: AtomicUsize, // sentences that are not over yet
    loud: AtomicU32,
    words: Mutex<Option<String>>,
}

enum Sound {
    Made(usize, String, Vec<i16>),
    Own(usize, String), // for the voice of Windows
    Quiet,
}

pub struct Voice {
    ask: mpsc::Sender<(usize, String)>,
    play: mpsc::Sender<Sound>,
    shared: Arc<Shared>,
}

impl Voice {
    /// `fetch` gives a sentence as a WAV file, or nothing when the PC cannot do that.
    pub fn start(fetch: impl Fn(&str) -> Option<Vec<u8>> + Send + 'static, changed: impl Fn() + Send + 'static) -> Self {
        let (ask, asked) = mpsc::channel::<(usize, String)>();
        let (play, sounds) = mpsc::channel();
        let shared = Arc::new(Shared::default());
        let (mine, to_player) = (shared.clone(), play.clone());
        std::thread::spawn(move || {
            fetch(""); // gets the voice on the PC ready while you talk
            let mut away = None; // the round in which the PC did not answer: the rest of that answer is not asked for
            for (round, words) in asked {
                if round != mine.round.load(SeqCst) {
                    continue;
                }
                let made = if away == Some(round) { None } else { fetch(&words).as_deref().and_then(samples) };
                if made.is_none() {
                    away = Some(round);
                }
                let _ = to_player.send(match made {
                    Some(sound) => Sound::Made(round, words, sound),
                    None => Sound::Own(round, words),
                });
            }
            // the voice is gone; the player ends with its last sender
        });
        let mine = shared.clone();
        std::thread::spawn(move || Player::new(mine).run(sounds, changed));
        Voice { ask, play, shared }
    }

    pub fn say(&self, words: &str) {
        self.shared.waiting.fetch_add(1, SeqCst);
        let _ = self.ask.send((self.shared.round.load(SeqCst), words.to_owned()));
    }
    pub fn hush(&self) {
        self.shared.round.fetch_add(1, SeqCst);
        self.shared.waiting.store(0, SeqCst);
        *self.shared.words.lock().unwrap() = None;
        let _ = self.play.send(Sound::Quiet);
    }
    /// Something is heard now, or will be in a moment.
    pub fn speaks(&self) -> bool {
        self.shared.waiting.load(SeqCst) > 0
    }
    /// The sentence that is heard right now.
    pub fn words(&self) -> Option<String> {
        self.shared.words.lock().unwrap().clone()
    }
    /// How loud it is at this moment, 0 to 1.
    pub fn loud(&self) -> f32 {
        f32::from_bits(self.shared.loud.load(SeqCst))
    }
}

/// 44 bytes of header, then 16-bit samples: what the PC sends.
fn samples(wav: &[u8]) -> Option<Vec<i16>> {
    (wav.len() > 44 + SLICE && wav.starts_with(b"RIFF")).then(|| wav[44..].chunks_exact(2).map(|b| i16::from_le_bytes([b[0], b[1]])).collect())
}

fn loudness(sound: &[i16]) -> Vec<f32> {
    sound.chunks(SLICE).map(|c| ((c.iter().map(|&s| (s as f32 / 32768.).powi(2)).sum::<f32>() / c.len() as f32).sqrt() * 5.).min(1.)).collect()
}

struct Part {
    words: String,
    from: u32,
    to: u32,
    loud: Vec<f32>,
    _sound: Vec<i16>, // Windows reads from it until the header says it is done
    header: Box<WAVEHDR>,
}

struct Player {
    shared: Arc<Shared>,
    out: Option<HWAVEOUT>,
    parts: VecDeque<Part>,
    own: Option<ISpVoice>,
    owns: VecDeque<String>, // for the voice of Windows
    speaking: bool,
}

impl Player {
    fn new(shared: Arc<Shared>) -> Self {
        let own = unsafe {
            let _ = CoInitializeEx(None, COINIT_MULTITHREADED);
            CoCreateInstance(&SpVoice, None, CLSCTX_ALL).ok()
        };
        Player { shared, out: None, parts: VecDeque::new(), own, owns: VecDeque::new(), speaking: false }
    }

    fn run(mut self, sounds: mpsc::Receiver<Sound>, changed: impl Fn()) {
        loop {
            let idle = self.parts.is_empty() && self.owns.is_empty() && !self.speaking;
            match sounds.recv_timeout(Duration::from_millis(if idle { 200 } else { 16 })) {
                Ok(Sound::Quiet) => self.quiet(),
                Ok(Sound::Made(round, words, sound)) if round == self.shared.round.load(SeqCst) => {
                    if !self.queue(&words, sound) {
                        self.owns.push_back(words);
                    }
                }
                Ok(Sound::Own(round, words)) if round == self.shared.round.load(SeqCst) => self.owns.push_back(words),
                Ok(_) | Err(mpsc::RecvTimeoutError::Timeout) => {}
                Err(mpsc::RecvTimeoutError::Disconnected) => break,
            }
            if self.step() {
                changed();
            }
        }
    }

    fn queue(&mut self, words: &str, sound: Vec<i16>) -> bool {
        unsafe {
            if self.out.is_none() {
                let format = WAVEFORMATEX { wFormatTag: WAVE_FORMAT_PCM as u16, nChannels: 1, nSamplesPerSec: RATE, nAvgBytesPerSec: RATE * 2, nBlockAlign: 2, wBitsPerSample: 16, cbSize: 0 };
                let mut out = HWAVEOUT::default();
                if waveOutOpen(Some(&mut out), WAVE_MAPPER, &format, None, None, CALLBACK_NULL) != MMSYSERR_NOERROR {
                    return false;
                }
                self.out = Some(out);
            }
            let Some(out) = self.out else { return false };
            let mut header = Box::new(WAVEHDR { lpData: windows::core::PSTR(sound.as_ptr() as *mut u8), dwBufferLength: sound.len() as u32 * 2, ..Default::default() });
            let size = size_of::<WAVEHDR>() as u32;
            if waveOutPrepareHeader(out, &mut *header, size) != MMSYSERR_NOERROR || waveOutWrite(out, &mut *header, size) != MMSYSERR_NOERROR {
                return false;
            }
            // the place only counts what was played, so a part begins where the one before ends
            let from = self.parts.back().map_or_else(|| self.place(), |p| p.to);
            self.parts.push_back(Part { words: words.to_owned(), from, to: from + sound.len() as u32, loud: loudness(&sound), _sound: sound, header });
        }
        true
    }

    fn place(&self) -> u32 {
        let Some(out) = self.out else { return 0 };
        let mut time = MMTIME { wType: TIME_SAMPLES, ..Default::default() };
        unsafe {
            waveOutGetPosition(out, &mut time, size_of::<MMTIME>() as u32);
            time.u.sample
        }
    }

    /// Sees what is over and what is heard now. Tells whether a sentence ended or another one began.
    fn step(&mut self) -> bool {
        let (mut ended, mut loud, mut words) = (0, 0., None);
        while self.parts.front().is_some_and(|p| p.header.dwFlags & WHDR_DONE != 0) {
            let mut part = self.parts.pop_front().unwrap();
            if let Some(out) = self.out {
                unsafe { waveOutUnprepareHeader(out, &mut *part.header, size_of::<WAVEHDR>() as u32) };
            }
            ended += 1;
        }
        if !self.parts.is_empty() {
            let now = self.place();
            if let Some(p) = self.parts.iter().find(|p| p.from <= now && now < p.to) {
                loud = p.loud.get((now - p.from) as usize / SLICE).copied().unwrap_or(0.);
                words = Some(p.words.clone());
            }
        } else if let Some(v) = &self.own {
            // the voice of Windows comes after what is still played, one sentence at a time
            unsafe {
                let mut now = SPVOICESTATUS::default();
                if self.speaking && v.GetStatus(&mut now, std::ptr::null_mut()).is_ok() && now.dwRunningState & SPRS_IS_SPEAKING.0 as u32 == 0 {
                    self.speaking = false;
                    self.owns.pop_front();
                    ended += 1;
                }
                if let Some(next) = self.owns.front() {
                    if !self.speaking {
                        self.speaking = v.Speak(&HSTRING::from(next.as_str()), (SPF_ASYNC.0 | SPF_IS_NOT_XML.0) as u32, None).is_ok();
                        if !self.speaking {
                            self.owns.pop_front();
                            return self.over(ended + 1, 0., None);
                        }
                    }
                    // it does not say how loud it is
                    let t = std::time::UNIX_EPOCH.elapsed().unwrap_or_default().as_secs_f64() % 1000.;
                    loud = (0.4 + 0.3 * (t * 17.).sin() * (t * 5.3).sin()) as f32;
                    words = Some(next.clone());
                }
            }
        } else {
            ended += self.owns.len();
            self.owns.clear();
        }
        self.over(ended, loud, words)
    }

    fn over(&self, ended: usize, loud: f32, words: Option<String>) -> bool {
        self.shared.loud.store(loud.to_bits(), SeqCst);
        let _ = self.shared.waiting.try_update(SeqCst, SeqCst, |n| Some(n.saturating_sub(ended)));
        let mut shown = self.shared.words.lock().unwrap();
        let other = *shown != words;
        *shown = words;
        other || ended > 0
    }

    fn quiet(&mut self) {
        unsafe {
            if let Some(out) = self.out {
                waveOutReset(out);
                for part in &mut self.parts {
                    waveOutUnprepareHeader(out, &mut *part.header, size_of::<WAVEHDR>() as u32);
                }
            }
            if let Some(v) = &self.own {
                let _ = v.Speak(PCWSTR::null(), (SPF_ASYNC.0 | SPF_PURGEBEFORESPEAK.0) as u32, None);
            }
        }
        self.parts.clear();
        self.owns.clear();
        self.speaking = false;
    }
}

impl Drop for Player {
    fn drop(&mut self) {
        self.quiet();
        if let Some(out) = self.out {
            unsafe { waveOutClose(out) };
        }
    }
}

fn bare(word: &str) -> String {
    word.chars().filter(|c| c.is_alphanumeric()).flat_map(char::to_lowercase).collect()
}

/// What the person said, without what the microphone heard of the voice itself. Empty when that was all.
pub fn own_words(heard: &str, spoken: &str) -> String {
    let words: Vec<&str> = heard.split_whitespace().collect();
    if spoken.is_empty() {
        return words.join(" ");
    }
    let known: std::collections::HashSet<String> = spoken.split_whitespace().map(bare).collect();
    let glued: String = spoken.split_whitespace().map(bare).collect(); // "light house" is "lighthouse" too
    let mine: Vec<bool> = words.iter().map(|w| bare(w)).map(|w| !known.contains(&w) && !(w.chars().count() > 3 && glued.contains(&w))).collect();
    let halt = |i: usize| mine[i] && ["stop", "wait", "no", "hold", "pause", "actually", "onyx", "hey"].contains(&bare(words[i]).as_str());
    // one strange word can be a mistake of the recognizer; two of three are somebody talking
    let from = (0..words.len()).find(|&i| halt(i) || mine[i] && mine[i + 1..].iter().take(2).any(|m| *m));
    from.map_or(String::new(), |i| words[i..].join(" "))
}

/// "Stop" and the like, and nothing else.
pub fn only_stop(words: &str) -> bool {
    let said = words.split_whitespace().map(bare).filter(|w| !["please", "ok", "okay", "onyx", "it", "now"].contains(&w.as_str())).collect::<Vec<_>>().join(" ");
    ["stop", "stop stop", "wait", "hold on", "cancel", "never mind", "nevermind", "be quiet", "shut up", "pause", "wait stop", "stop talking"].contains(&said.as_str())
}

/// Ends Reflex.
pub fn says_end(words: &str) -> bool {
    let said = words.split_whitespace().map(bare).collect::<Vec<_>>().join(" ");
    ["stop listening", "stop reflex", "end reflex", "exit reflex", "quit reflex", "close reflex", "turn off reflex"].contains(&said.as_str())
}

/// What the recognizer makes out of silence and noise.
pub fn noise(words: &str) -> bool {
    let said = words.split_whitespace().map(bare).collect::<Vec<_>>().join(" ");
    ["", "you", "thank you", "thanks for watching", "thank you for watching", "bye", "uh", "um", "hmm", "so"].contains(&said.as_str())
}

/// How long a pause has to be until a sentence counts as over: longer when it plainly goes on.
pub fn patience(words: &str) -> f32 {
    let last = words.split_whitespace().last().unwrap_or("");
    let goes_on = last.ends_with([',', '-', '…']) || ["and", "or", "but", "so", "because", "um", "uh", "like", "then", "the", "a", "an", "to", "of", "for", "with", "in", "on", "my", "that", "if", "is", "can", "you", "i", "want"].contains(&bare(last).as_str());
    if goes_on { 3.8 } else { 2.4 }
}

/// Whole sentences only; the rest comes when all of it is there. The list only ever grows at its end.
pub fn sentences(text: &str, all: bool) -> Vec<String> {
    let (mut out, mut now) = (Vec::new(), String::new());
    let mut letters = text.chars().peekable();
    while let Some(c) = letters.next() {
        now.push(c);
        if c == '\n' || ".!?…".contains(c) && matches!(letters.peek(), Some(' ' | '\n')) {
            if !now.trim().is_empty() {
                out.push(now.trim().to_owned());
            }
            now.clear();
        }
    }
    if all && !now.trim().is_empty() {
        out.push(now.trim().to_owned());
    }
    out
}

/// Without the signs of Markdown, code, tables and addresses.
pub fn plain(text: &str) -> String {
    let (mut code, mut out) = (false, Vec::new());
    for line in text.split('\n') {
        let bare = line.trim_start();
        if bare.starts_with("```") {
            if !code {
                out.push("The code is in the chat.".to_owned());
            }
            code = !code;
        } else if !code && !bare.starts_with('|') {
            let mut words = line.to_owned();
            while let Some(mid) = words.find("](") {
                let (Some(from), Some(to)) = (words[..mid].rfind('['), words[mid..].find(')')) else { break };
                words = format!("{}{}{}", words[..from].trim_end_matches('!'), &words[from + 1..mid], &words[mid + to + 1..]);
            }
            let words: Vec<&str> = words.split(' ').filter(|w| !w.starts_with("http://") && !w.starts_with("https://")).collect();
            out.push(words.join(" ").replace(['*', '_', '`', '#', '>', '~'], ""));
        }
    }
    out.join("\n")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_whole_sentences_are_read() {
        assert_eq!(sentences("It is 3.5 miles. Then", false), ["It is 3.5 miles."]);
        assert_eq!(sentences("It is 3.5 miles. Then", true), ["It is 3.5 miles.", "Then"]);
        assert_eq!(plain("**Hi** [there](https://x.y) https://z\n```js\nlet a;\n```\n| a |\nend"), "Hi there\nThe code is in the chat.\nend");
    }

    #[test]
    fn the_person_is_told_from_the_voice() {
        let spoken = "The lighthouse was built in 1822 and still works today.";
        assert_eq!(own_words("the light house was built in 1822", spoken), "", "two words for one are still the voice");
        assert_eq!(own_words("was built in stop", spoken), "stop");
        assert_eq!(own_words("still works today I meant the red one", spoken), "I meant the red one");
        assert_eq!(own_words("open it", ""), "open it");
        assert!(only_stop("Stop, please.") && !only_stop("stop the music") && noise("Thank you.") && !noise("yes"));
        assert!(patience("open firefox and") > patience("open firefox."));
    }

    #[test]
    fn a_wav_becomes_samples() {
        let mut wav = b"RIFF".to_vec();
        wav.resize(44, 0);
        wav.extend((0..960).flat_map(|n| if n < 480 { 0i16.to_le_bytes() } else { 16384i16.to_le_bytes() }));
        let sound = samples(&wav).unwrap();
        assert_eq!((sound.len(), loudness(&sound)), (960, vec![0., 1.]));
        assert!(samples(b"not a sound").is_none());
    }

    /// Needs a sound device; run by hand. Sounds of its own, so that no PC is needed.
    #[test]
    #[ignore]
    fn the_voice_starts_and_ends() {
        let tone = |words: &str| {
            let mut wav = b"RIFF".to_vec();
            wav.resize(44, 0);
            wav.extend((0..RATE as usize / 2).flat_map(|n| (((n as f32 * 0.06).sin() * 900.) as i16).to_le_bytes()));
            (words != "Windows speaks.").then_some(wav)
        };
        let v = Voice::start(tone, || {});
        for words in ["One.", "Two.", "Windows speaks."] {
            v.say(words);
        }
        let mut heard = vec![];
        for _ in 0..500 {
            if let Some(w) = v.words()
                && heard.last() != Some(&w)
            {
                heard.push(w);
            }
            if !v.speaks() {
                break;
            }
            std::thread::sleep(Duration::from_millis(20));
        }
        assert_eq!((heard.join(" "), v.speaks()), ("One. Two. Windows speaks.".to_owned(), false));
        v.say("Three.");
        std::thread::sleep(Duration::from_millis(250));
        assert!(v.speaks() && v.loud() > 0.);
        v.hush();
        std::thread::sleep(Duration::from_millis(100));
        assert!(!v.speaks() && v.words().is_none());
    }
}
