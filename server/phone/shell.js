// What the Android and Linux apps add around this page, and listening for browsers that cannot do it themselves.
const shell = window.OnyxShell || null;  // set by the app around the page: alert(title, words, chat), busy(on), listen(lang), quiet()

/** Speech as the browsers offer it, but heard by the phone itself in the Android app, or else by your own PC. */
class Heard {
  static available() { return Promise.resolve('available'); }
  static install() { return Promise.resolve(true); }
  get processLocally() { return true; }
  set processLocally(_) { }
  tell(words, last) { this.onresult?.({results: words.map((transcript, i) => Object.assign([{transcript}], {isFinal: last || i < words.length - 1}))}); }
  fail(error) { this.onerror?.({error}); this.end(); }
  end() { if (this.over) return; this.over = true; this.stream?.getTracks().forEach(t => t.stop()); this.sound?.close(); clearInterval(this.watch); if (Heard.now === this) Heard.now = null; this.onend?.(); }
  async start() {
    Heard.now?.abort();
    Heard.now = this;
    if (shell?.listen) { this.done = []; shell.listen(this.lang || navigator.language || 'en-US'); return; }
    try { this.stream = await navigator.mediaDevices.getUserMedia({audio: true}); } catch { return this.fail('not-allowed'); }
    if (this.over) return this.stream.getTracks().forEach(t => t.stop());
    this.kept = [];
    this.record();
    // a pause ends a part: the PC writes it down while you go on
    this.sound = new AudioContext();
    const ear = this.sound.createAnalyser(), wave = new Float32Array(1024);
    this.sound.createMediaStreamSource(this.stream).connect(ear);
    let quiet = 0;
    this.watch = setInterval(() => {
      ear.getFloatTimeDomainData(wave);
      if (Math.sqrt(wave.reduce((all, v) => all + v * v, 0) / wave.length) > .012) { this.spoke = true; quiet = 0; } else quiet++;
      if (this.spoke && quiet > 9) { quiet = 0; this.cut(); }
    }, 100);
  }
  record() {
    const place = this.kept.push('') - 1, tape = this.tape = new MediaRecorder(this.stream), parts = [];
    this.spoke = false;
    tape.ondataavailable = e => parts.push(e.data);
    tape.told = new Promise(done => {
      tape.onstop = async () => {
        if (tape.useful && !this.gone) {
          try {
            const said = await (await fetch('/transcribe', {method: 'POST', headers: {'Content-Type': tape.mimeType}, body: new Blob(parts, {type: tape.mimeType})})).json();
            if (said.error) throw new Error(said.error);
            this.kept[place] = (place ? ' ' : '') + said.text.trim();
            if (!this.gone && said.text.trim()) this.tell(this.kept, false);
          } catch { if (!this.gone) this.onerror?.({error: 'the PC did not answer'}); }
        }
        done();
      };
    });
    (this.tapes ||= []).push(tape.told);
    tape.start();
  }
  cut() { this.tape.useful = this.spoke; this.tape.stop(); this.record(); }
  async stop() {
    if (this.over) return;
    if (shell?.listen) return shell.quiet();
    if (!this.tape) return this.end();
    clearInterval(this.watch);
    this.tape.useful = this.spoke;
    this.tape.stop();
    this.stream.getTracks().forEach(t => t.stop());
    await Promise.all(this.tapes);
    if (!this.gone) this.end();
  }
  abort() { this.gone = true; if (shell?.listen) shell.quiet(); if (this.tape?.state === 'recording') this.tape.stop(); this.end(); }
}
/** From the Android app: words so far, whether they are final, or that listening is over. */
window.onyxHeard = (kind, words) => {
  const ear = Heard.now;
  if (!ear || ear.gone) return;
  if (kind === 'part') ear.tell([...ear.done, words], false);
  else if (kind === 'final') { if (words) { ear.done.push((ear.done.length ? ' ' : '') + words); ear.tell(ear.done, true); } }
  else if (kind === 'error') ear.fail(words);
  else ear.end();
};
if (shell || !(window.SpeechRecognition || window.webkitSpeechRecognition)) {
  const can = shell?.listen || navigator.mediaDevices?.getUserMedia && window.MediaRecorder;
  if (can) { window.SpeechRecognition = Heard; addEventListener('DOMContentLoaded', () => { document.getElementById('mic').hidden = false; }); }
}

/** Alerts of the app around the page: only while you are not looking at it. */
const outside = (title, words, chat) => { if (shell && document.hidden) shell.alert(title, words || '', chat || ''); };
