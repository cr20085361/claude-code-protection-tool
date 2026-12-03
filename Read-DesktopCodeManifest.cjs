// Read public vendor metadata without executing installed application code.
const fs = require('node:fs');
const crypto = require('node:crypto');
const archive = process.argv[2];
if (!archive) throw new Error('Expected installed app.asar path');
const fd = fs.openSync(archive, 'r');
try {
  const header = Buffer.alloc(16);
  fs.readSync(fd, header, 0, 16, 0);
  const raw = Buffer.alloc(header.readUInt32LE(12));
  fs.readSync(fd, raw, 0, raw.length, 16);
  const tree = JSON.parse(raw.toString());
  const offset = 8 + header.readUInt32LE(4);
  const buildFiles = tree.files['.vite'].files.build.files;
  const readBuildJs = fileName => {
    if (!fileName.endsWith('.js') || !Object.hasOwn(buildFiles, fileName)) return null;
    const fileEntry = buildFiles[fileName];
    if (!fileEntry || fileEntry.unpacked) return null;
    const buf = Buffer.alloc(fileEntry.size);
    fs.readSync(fd, buf, 0, buf.length, offset + Number(fileEntry.offset));
    return { buffer: buf, source: buf.toString() };
  };
  let found;
  for (const [name, entry] of Object.entries(buildFiles)) {
    if (!name.endsWith('.js') || entry.unpacked) continue;
    const loaded = readBuildJs(name);
    if (!loaded) continue;
    const { buffer, source } = loaded;
    // Vendor minification changes function names between releases. Read only JSON
    // data, without evaluating any JavaScript from the installed application.
    const candidates = [...source.matchAll(/JSON\.parse\('(\{"version":[\s\S]*?)'\)/g)]
      .map(match => { try { return JSON.parse(match[1]); } catch { return null; } })
      .filter(value => value?.manifest?.platforms?.['win32-x64'] && value.baseUrl);
    if (!candidates.length) continue;
    if (candidates.length !== 1) throw new Error('Ambiguous embedded Code manifests');
    const manifest = candidates[0];
    if (!/^\d+\.\d+\.\d+$/.test(manifest.version)
        || manifest.manifest.version !== manifest.version
        || !/^https:\/\/downloads\.claude\.ai\/claude-code-releases(?:\/rc\/[a-f0-9]{40})?$/.test(manifest.baseUrl)
        || manifest.manifest.platforms['win32-x64'].binary !== 'claude.exe.zst'
        || !/^[a-f0-9]{64}$/.test(manifest.manifest.platforms['win32-x64'].checksum)) {
      throw new Error('Unexpected official Code manifest schema or source');
    }
    const msixAutomaticCodeUpdatesDisabled = source.includes('[CCD-autoupdate] Disabled: MSIX install');
    // Desktop 18.x splits the managed config schema (flatKey:"disableAutoUpdates")
    // into a sibling build chunk (managedConfigSchemas.js) required by the main chunk.
    // Accept the schema only from the manifest chunk itself or a sibling .js chunk
    // explicitly loaded by it via relative require("./...").
    let desktopUpdatePolicyChunk = source.includes('flatKey:"disableAutoUpdates"') ? name : null;
    if (!desktopUpdatePolicyChunk) {
      const requiredSiblings = [...new Set(
        [...source.matchAll(/require\(\s*["']\.\/([^"'/\\]+\.js)["']\s*\)/g)].map(match => match[1])
      )];
      requiredSiblings.sort((a, b) => (a === 'managedConfigSchemas.js' ? -1 : b === 'managedConfigSchemas.js' ? 1 : 0));
      for (const sibling of requiredSiblings) {
        const siblingLoaded = readBuildJs(sibling);
        if (siblingLoaded && siblingLoaded.source.includes('flatKey:"disableAutoUpdates"')) {
          desktopUpdatePolicyChunk = sibling;
          break;
        }
      }
    }
    const desktopUpdatePolicySupported = Boolean(desktopUpdatePolicyChunk);
    // Desktop 5.x+ permits Code updates in online MSIX installs. Its polling
    // callback returns before checking/downloading when the existing managed
    // disableAutoUpdates policy is enabled. Recognize that guard, not just its
    // log message (the offline/preseeded-MSIX message alone is insufficient).
    const identifier = '[A-Za-z_$][\\w$]*';
    const enterprisePolicyGuard = new RegExp(
      String.raw`if\s*\(\s*${identifier}\(\)\.autoUpdate\.disabled\s*\)\s*\{\s*(${identifier})\s*\|\|\s*\(\s*\1\s*=\s*!0\s*,\s*${identifier}\.info\("\[CCD-autoupdate\] Disabled by enterprise policy"\)\s*\)\s*;\s*return\s*;?\s*\}`);
    const enterpriseCodePolicySupported = desktopUpdatePolicySupported && enterprisePolicyGuard.test(source);
    found = {
      desktopCodeVersion: manifest.version,
      baseUrl: manifest.baseUrl,
      platform: manifest.manifest.platforms['win32-x64'],
      sourceChunk: name,
      sourceChunkSha256: crypto.createHash('sha256').update(buffer).digest('hex'),
      desktopUpdatePolicyChunk,
      msixAutomaticCodeUpdatesDisabled,
      desktopUpdatePolicySupported,
      codeAutomaticUpdatesControlled: msixAutomaticCodeUpdatesDisabled || enterpriseCodePolicySupported,
      codeAutoUpdateControl: msixAutomaticCodeUpdatesDisabled ? 'msix-disabled'
        : enterpriseCodePolicySupported ? 'enterprise-policy' : 'unverified',
    };
    break;
  }
  if (!found) throw new Error('Pinned Code manifest not found; review this app version');
  process.stdout.write(JSON.stringify(found));
} finally { fs.closeSync(fd); }
