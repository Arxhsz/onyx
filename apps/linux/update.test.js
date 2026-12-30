const assert = require('node:assert/strict'), crypto = require('node:crypto'), fs = require('node:fs'), http = require('node:http'), os = require('node:os'), path = require('node:path');
const { newer, download, look } = require('./update.js');
const proof = 'a'.repeat(64), said = (tag, digest = 'sha256:' + proof, url = 'https://github.com/a/b.AppImage') => ({ tag_name: tag, assets: [{ name: 'Onyx-Linux.AppImage', size: 5, digest, browser_download_url: url }] });
(async () => {
  assert.equal(newer(said('v1.10.0'), '1.9.9', '.AppImage').version, '1.10.0');
  for (const [tag, than] of [['v1.1.0', '1.1.0'], ['v1.0.9', '1.1.0'], ['nightly', '1.1.0']]) assert.equal(newer(said(tag), than, '.AppImage'), null);
  assert.equal(newer(said('v9.0.0'), '1.0.0', '.deb'), null);
  assert.equal(newer(said('v9.0.0', null), '1.0.0', '.AppImage'), null);
  assert.equal(newer(said('v9.0.0', undefined, 'https://example.com/x'), '1.0.0', '.AppImage'), null);
  const data = crypto.randomBytes(3e5), server = http.createServer((_, r) => r.end(data)).listen(0, '127.0.0.1');
  await new Promise(on => server.once('listening', on));
  const to = path.join(fs.mkdtempSync(path.join(os.tmpdir(), 'onyx-')), 'Onyx.AppImage'), address = `http://127.0.0.1:${server.address().port}/`;
  fs.writeFileSync(to, 'old');
  await assert.rejects(download({ address, size: data.length, proof }, to), /damaged/);
  assert.equal(fs.readFileSync(to, 'utf8'), 'old');  // a bad download never replaces the app
  assert.ok(!fs.existsSync(to + '.part'));
  await download({ address, size: data.length, proof: crypto.createHash('sha256').update(data).digest('hex') }, to);
  assert.ok(fs.readFileSync(to).equals(data));
  server.close();
  if (process.env.ONLINE) console.log('GitHub:', (await look('0.0.1', '.AppImage')).version);
  console.log('Updates: all fine');
})().catch(problem => { console.error(problem); process.exit(1); });
