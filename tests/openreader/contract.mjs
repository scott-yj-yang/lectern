// OpenReader contract test: drives the plugin's real OpenAI Compatible provider
// (src/core/providers/compatible.ts) against a running academic-tts server,
// exactly as Zotero would: Test connection, voice discovery, synthesis,
// prefetch-style concurrency, >4096-character segments and error messages.
//
//   node --import ./tests/openreader/resolve-ts.mjs tests/openreader/contract.mjs \
//        <openreader-src> <base-url> <api-key> [voices...]
import { execFileSync } from 'node:child_process';
import { mkdtempSync, readFileSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';

const [src, baseURL, apiKey, ...voiceArgs] = process.argv.slice(2);
const { createCompatibleProvider } = await import(pathToFileURL(join(src, 'src/core/providers/compatible.ts')).href);
const { SPEECH_INPUT_MAX } = await import(pathToFileURL(join(src, 'src/core/providers/openai-compatible.ts')).href);

const out = mkdtempSync(join(tmpdir(), 'openreader-contract-'));
const results = [];
let failures = 0;
const make = (over = {}) => createCompatibleProvider({ baseURL, apiKey, model: 'academic-tts', voices: '', headers: {}, ...over }, { fetch });

function duration(blob, name) {
  return blob.arrayBuffer().then((buf) => {
    const file = join(out, name);
    writeFileSync(file, Buffer.from(buf));
    const probe = execFileSync('ffprobe', ['-v', 'error', '-show_entries', 'format=duration:stream=codec_name,sample_rate', '-of', 'json', file]);
    const info = JSON.parse(probe.toString());
    return { seconds: Number(info.format.duration), codec: info.streams[0].codec_name, rate: Number(info.streams[0].sample_rate), bytes: buf.byteLength };
  });
}

async function check(name, fn) {
  const t0 = performance.now();
  try {
    const detail = await fn();
    results.push({ name, ok: true, ms: Math.round(performance.now() - t0), detail });
  } catch (e) {
    failures++;
    results.push({ name, ok: false, ms: Math.round(performance.now() - t0), error: String(e?.message ?? e) });
  }
}

const provider = make();
const signal = new AbortController().signal;

await check('Test connection: listModels (connection probe)', async () => {
  const models = await provider.listModels();
  if (!models.includes('academic-tts')) throw new Error(`models: ${models}`);
  await provider.checkConnection();
  return models;
});

let voices = [];
await check('Voice discovery: GET /v1/audio/voices', async () => {
  voices = await provider.listVoices();
  if (!voices.length) throw new Error('no voices');
  return voices.map((v) => `${v.id} [${v.label}] ${v.locale}`);
});
const wanted = voiceArgs.length ? voiceArgs : voices.map((v) => v.id);
const primary = wanted[0];

await check('Manual voice list (comma-separated) overrides discovery', async () => {
  const listed = await make({ voices: 'drama3-narrator, drama3-narrator-int8' }).listVoices();
  if (listed.map((v) => v.id).join() !== 'drama3-narrator,drama3-narrator-int8') throw new Error(JSON.stringify(listed));
  return listed.map((v) => v.id);
});

await check('Base URL written with /v1 and a trailing slash', async () => {
  return await make({ baseURL: baseURL.replace(/\/$/, '') + '/v1/' }).listModels();
});

for (const voice of wanted) {
  await check(`Test connection: checkSynthesis("${voice}") ('Hi')`, async () => {
    await provider.checkSynthesis(voice);
    return 'ok';
  });
  await check(`synthesize sentence with ${voice}`, async () => {
    const text = 'Optogenetic silencing of GABAergic interneurons altered reaching kinematics in mice.';
    const result = await provider.synthesize(text, { voice, signal });
    if (result.timestamps) throw new Error('unexpected timestamps');
    return { type: result.audio.type, ...(await duration(result.audio, `${voice}.mp3`)) };
  });
}

await check(`Prefetch-style concurrency: 3 sentences at once (${primary})`, async () => {
  const sentences = [
    'Place cells in the hippocampus encode the animal position.',
    'Grid cells in the entorhinal cortex form a hexagonal lattice.',
    'Head direction cells fire when the animal faces a particular direction.',
  ];
  const t0 = performance.now();
  const clips = await Promise.all(sentences.map((s) => provider.synthesize(s, { voice: primary, signal })));
  const info = await Promise.all(clips.map((c, i) => duration(c.audio, `concurrent-${i}.mp3`)));
  return { wall_ms: Math.round(performance.now() - t0), seconds: info.map((i) => i.seconds) };
});

await check(`Segment over ${SPEECH_INPUT_MAX} characters: split, synthesized concurrently, MP3s joined`, async () => {
  const corpus = JSON.parse(readFileSync(new URL('../../bench/passages/academic.json', import.meta.url)));
  const sentences = [...corpus.reading_sequence, ...corpus.paragraphs.map((p) => p.text), ...corpus.long_complex.map((p) => p.text)];
  let text = '';
  for (let i = 0; text.length <= SPEECH_INPUT_MAX + 150; i++) text += sentences[i % sentences.length] + ' ';
  text = text.trim();
  const result = await provider.synthesize(text, { voice: primary, signal });
  const info = await duration(result.audio, 'long-joined.mp3');
  const rate = text.length / info.seconds;
  // Natural English narration is roughly 11-18 characters per second
  if (rate < 9 || rate > 20) throw new Error(`implausible pace: ${rate.toFixed(1)} chars/s (${info.seconds}s for ${text.length} chars)`);
  return { chars: text.length, chars_per_s: Number(rate.toFixed(1)), ...info };
});

await check('Wrong API key is reported as an auth error', async () => {
  try {
    await make({ apiKey: 'wrong' }).listModels();
  } catch (e) {
    if (e.kind === 'auth') return e.message;
    throw e;
  }
  throw new Error('accepted a wrong key');
});

await check('Unknown voice error names the valid voices', async () => {
  try {
    await provider.synthesize('Hello.', { voice: 'alloy', signal });
  } catch (e) {
    if (/drama3-narrator/.test(e.message)) return e.message;
    throw e;
  }
  throw new Error('accepted an unknown voice');
});

console.log(JSON.stringify({ baseURL, out, failures, results }, null, 2));
process.exit(failures ? 1 : 0);
