import { spawn } from 'node:child_process';

// The audio comes from outside: no files or network from inside it, and no endless conversion.
const LIMITS = { timeout: 30_000, killSignal: 'SIGKILL' };

/** Any audio the watch records (m4a/wav/caf) -> OGG/Opus mono, the format WhatsApp voice notes use. */
export function toOpus(input) {
  return new Promise((resolve, reject) => {
    const ff = spawn('ffmpeg', ['-v', 'error', '-protocol_whitelist', 'pipe', '-i', 'pipe:0', '-vn', '-c:a', 'libopus', '-b:a', '32k',
      '-ar', '48000', '-ac', '1', '-application', 'voip', '-t', '301', '-f', 'ogg', 'pipe:1'], LIMITS);
    const out = [], err = [];
    ff.stdout.on('data', d => out.push(d));
    ff.stderr.on('data', d => err.push(d));
    ff.on('error', reject);
    ff.stdin.on('error', () => {});
    ff.on('close', code => {
      const buf = Buffer.concat(out);
      if (code !== 0 || buf.length < 100) {
        return reject(new Error('audio conversion failed: ' + Buffer.concat(err).toString().slice(0, 200)));
      }
      resolve(buf);
    });
    ff.stdin.end(input);
  });
}

/** Duration in whole seconds, used for the voice note length shown in WhatsApp. */
export function durationSeconds(input) {
  return new Promise((resolve) => {
    const p = spawn('ffprobe', ['-v', 'error', '-protocol_whitelist', 'pipe', '-show_entries', 'format=duration', '-of', 'csv=p=0', 'pipe:0'], LIMITS);
    let s = '';
    p.stdout.on('data', d => (s += d));
    p.on('error', () => resolve(1));
    p.stdin.on('error', () => {});
    p.on('close', () => resolve(Math.max(1, Math.round(parseFloat(s)) || 1)));
    p.stdin.end(input);
  });
}
