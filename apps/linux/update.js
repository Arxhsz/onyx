// New versions of Onyx: asks the public page on GitHub now and then, and installs one when the person says so.
const crypto = require('node:crypto'), fs = require('node:fs'), path = require('node:path');
const { Readable } = require('node:stream');
const PAGE = 'https://api.github.com/repositories/1517484369/releases/latest';

const number = version => { const m = /^v?(\d+)\.(\d+)\.(\d+)$/.exec(String(version)); return m && m.slice(1).map(Number); };
const above = (a, b) => { for (let i = 0; i < 3; i++) if (a[i] !== b[i]) return a[i] > b[i]; return false; };

/** The release in GitHub's answer, when it is newer and says what its file must be. */
function newer(said, than, ending) {
  const there = number(said?.tag_name), here = number(than);
  if (!there || !here || !above(there, here) || said.draft || said.prerelease) return null;
  const file = (said.assets || []).find(a => a.name.endsWith(ending));
  const proof = /^sha256:([0-9a-f]{64})$/i.exec(file?.digest || '')?.[1].toLowerCase();
  if (!proof || !file.browser_download_url.startsWith('https://github.com/')) return null;
  return { version: there.join('.'), name: path.basename(file.name), address: file.browser_download_url, size: file.size, proof };
}

async function look(than, ending) {
  const reply = await fetch(PAGE, { headers: { Accept: 'application/vnd.github+json', 'User-Agent': 'onyx' }, signal: AbortSignal.timeout(20000) });
  if (!reply.ok) throw new Error('GitHub does not answer.');
  return newer(await reply.json(), than, ending);
}

/** Downloads beside `to` and only puts a file there that is what the release says. */
async function download(release, to, tell = () => { }) {
  const part = to + '.part', sum = crypto.createHash('sha256');
  let have = 0;
  try {
    const reply = await fetch(release.address, { headers: { 'User-Agent': 'onyx' } });
    if (!reply.ok) throw new Error('GitHub does not answer.');
    const file = fs.createWriteStream(part, { mode: 0o755 });
    for await (const piece of Readable.fromWeb(reply.body)) {
      have += piece.length;
      if (have > release.size) break;
      sum.update(piece);
      if (!file.write(piece)) await new Promise((on, off) => { file.once('drain', on); file.once('error', off); });
      tell(have / release.size);
    }
    await new Promise((on, off) => { file.once('error', off); file.end(on); });
    if (have !== release.size || sum.digest('hex') !== release.proof) throw new Error('The download arrived damaged and was thrown away. Try again.');
    fs.renameSync(part, to);
  } catch (problem) { fs.rmSync(part, { force: true }); throw problem; }
}
module.exports = { look, newer, download };
