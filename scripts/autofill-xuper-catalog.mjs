import {execFileSync, spawnSync} from 'node:child_process';
import {readFile, stat, writeFile} from 'node:fs/promises';
import {fileURLToPath} from 'node:url';
import path from 'node:path';
import autofill from '../admin/catalog-autofill.js';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const catalogPath = path.join(root, 'catalog.json');
const xuperApi = process.env.XUPER_API_URL || 'https://hourtv-adming.vercel.app/api/xuper';
const tmdbApi = process.env.TMDB_PROXY_URL || 'https://hourtv-adming.vercel.app/api/tmdb';
const isDryRun = process.argv.includes('--dry-run');

const pause = ms => new Promise(resolve => setTimeout(resolve, ms));

async function getJson(url, {attempts = 6, allowDeployWait = false} = {}) {
  let lastError = new Error('request_failed');
  for (let attempt = 0; attempt < attempts; attempt++) {
    try {
      const response = await fetch(url, {signal:AbortSignal.timeout(45_000), headers:{'accept':'application/json'}});
      const body = await response.json().catch(() => ({}));
      if (response.ok) return body;
      const apiError = String(body.error || '');
      if (response.status === 500 && /Falta la clave de TMDB/.test(apiError))
        throw new Error('tmdb_proxy_not_configured');
      if (/TMDB 404/.test(apiError)) throw new Error('tmdb_not_found');
      const retryable = response.status === 429 || [408, 425, 500, 502, 503, 504].includes(response.status);
      if (allowDeployWait && [400, 404, 500, 502, 503, 504].includes(response.status))
        throw new Error('api_deploying');
      if (!retryable) throw new Error('http_' + response.status);
      const retryAfter = Number(response.headers.get('retry-after'));
      await pause(Number.isFinite(retryAfter) && retryAfter > 0
        ? Math.min(retryAfter * 1000, 60_000)
        : Math.min(1000 * (2 ** attempt), 30_000));
      lastError = new Error('http_' + response.status);
    } catch (error) {
      lastError = error;
      if (['tmdb_not_found','tmdb_proxy_not_configured'].includes(error.message) || /^http_4/.test(error.message)) throw error;
      if (attempt + 1 < attempts) await pause(Math.min(1000 * (2 ** attempt), 30_000));
    }
  }
  throw lastError;
}

async function waitForSummaryApi() {
  const deadline = Date.now() + 20 * 60_000;
  while (Date.now() < deadline) {
    try {
      const data = await getJson(tmdbApi + '?action=summary&type=tv&id=18165', {attempts:1, allowDeployWait:true});
      if (Number(data.tmdbId) === 18165 && data.tmdbType === 'tv') return;
    } catch (error) {
      if (error.message === 'tmdb_proxy_not_configured')
        throw new Error('TMDB proxy is not configured in production.');
      if (error.message === 'http_500') throw new Error('TMDB proxy is not configured in production.');
    }
    console.log('Waiting for the TMDB summary endpoint to finish deploying.');
    await pause(15_000);
  }
  throw new Error('TMDB summary endpoint did not become ready before timeout.');
}

async function loadXuperItems() {
  const first = await getJson(xuperApi + '?action=index&page=1');
  if (!Array.isArray(first.items) || !Number.isInteger(first.total) || first.total < 0 || first.total > 100_000)
    throw new Error('Xuper returned an invalid catalog index.');
  const items = [...first.items];
  const pages = Math.ceil(first.total / 500);
  for (let page = 2; page <= pages; page += 3) {
    const requests = Array.from({length:Math.min(3, pages - page + 1)}, (_, index) =>
      getJson(xuperApi + '?action=index&page=' + (page + index)));
    const batch = await Promise.all(requests);
    for (const result of batch) {
      if (!Array.isArray(result.items) || result.total !== first.total)
        throw new Error('Xuper catalog changed while its pages were loading.');
      items.push(...result.items);
    }
  }
  if (items.length !== first.total) throw new Error('Xuper returned an incomplete catalog.');
  return items;
}

function missingSummary(items, catalog) {
  const fields = {};
  const types = {};
  let eligible = 0;
  for (const item of items) {
    types[item.mediaType] = (types[item.mediaType] || 0) + 1;
    if (!['movie','series'].includes(item.mediaType)) continue;
    eligible++;
    const patch = catalog.xuperOverrides?.[item.id]?.title || {};
    for (const field of autofill.xuperMissingFields(item, patch)) fields[field] = (fields[field] || 0) + 1;
  }
  return {total:items.length, eligible, types, missingFields:fields};
}

async function persistCatalog() {
  await writeFile(catalogPath, JSON.stringify(catalog) + '\n', 'utf8');
}

function gitText(args) {
  return execFileSync('git', args, {cwd:root, encoding:'utf8', stdio:['ignore','pipe','ignore']}).trim();
}

function mergeRecord(local = {}, remote = {}) {
  const result = {...local};
  for (const [key,value] of Object.entries(remote)) {
    const previous = result[key];
    if (value && typeof value === 'object' && !Array.isArray(value) &&
        previous && typeof previous === 'object' && !Array.isArray(previous))
      result[key] = mergeRecord(previous,value);
    else if (!autofill.isMissing(value) || !(key in result)) result[key] = value;
  }
  return result;
}

function mergeRemoteCatalog(remote) {
  const local = {...catalog};
  const localOverrides = local.xuperOverrides || {};
  const remoteOverrides = remote.xuperOverrides || {};
  const mergedOverrides = {};
  for (const id of new Set([...Object.keys(localOverrides), ...Object.keys(remoteOverrides)])) {
    const localEntry = localOverrides[id] || {};
    const remoteEntry = remoteOverrides[id] || {};
    const entry = mergeRecord(localEntry,remoteEntry);
    entry.title = mergeRecord(localEntry.title,remoteEntry.title);
    entry.episodes = mergeRecord(localEntry.episodes,remoteEntry.episodes);
    const localMarker = localEntry.tmdbAutofill;
    const remoteMarker = remoteEntry.tmdbAutofill;
    if (localMarker && remoteMarker)
      entry.tmdbAutofill = Number(remoteMarker.retryAfter || 0) >= Number(localMarker.retryAfter || 0) ? remoteMarker : localMarker;
    else if (localMarker || remoteMarker) entry.tmdbAutofill = localMarker || remoteMarker;
    mergedOverrides[id] = entry;
  }
  const merged = {...local,...remote,xuperOverrides:mergedOverrides};
  for (const key of Object.keys(catalog)) delete catalog[key];
  Object.assign(catalog,merged);
}

async function commitCheckpoint(processed, total) {
  if (process.env.GITHUB_ACTIONS !== 'true') return;
  for (let attempt = 1; attempt <= 5; attempt++) {
    try {
      execFileSync('git', ['fetch','origin','master'], {cwd:root, stdio:'ignore'});
      const remoteIsAncestor = spawnSync('git',['merge-base','--is-ancestor','origin/master','HEAD'],{cwd:root,stdio:'ignore'}).status === 0;
      if (!remoteIsAncestor) {
        const remote = JSON.parse(gitText(['show','origin/master:catalog.json']));
        mergeRemoteCatalog(remote);
        // This reset is confined to the disposable GitHub Actions checkout; the merged catalog remains in memory.
        execFileSync('git',['reset','--hard','origin/master'],{cwd:root,stdio:'ignore'});
        await persistCatalog();
      }
      execFileSync('git', ['add', '--', 'catalog.json'], {cwd:root, stdio:'ignore'});
      const diff = spawnSync('git', ['diff', '--cached', '--quiet'], {cwd:root, stdio:'ignore'});
      if (diff.status === 1)
        execFileSync('git', ['-c','user.name=github-actions[bot]','-c','user.email=41898282+github-actions[bot]@users.noreply.github.com',
          'commit','-m',`chore(catalog): Xuper TMDB checkpoint ${processed}/${total}`], {cwd:root, stdio:'inherit'});
      else if (diff.status !== 0) throw new Error('Could not inspect the catalog checkpoint.');
      execFileSync('git', ['push','origin','HEAD:master'], {cwd:root, stdio:'inherit'});
      return;
    } catch (error) {
      if (attempt === 5) throw error;
      console.log(`Catalog checkpoint push failed; retry ${attempt}/5.`);
      await pause(1500 * attempt);
    }
  }
}

let catalog;
async function main() {
  catalog = JSON.parse(await readFile(catalogPath, 'utf8'));
  const items = await loadXuperItems();
  if (isDryRun) {
    console.log(JSON.stringify(missingSummary(items, catalog), null, 2));
    return;
  }

  await waitForSummaryApi();
  const result = await autofill.completeXuperCatalog({
    items, catalog, concurrency:Number(process.env.TMDB_CONCURRENCY) || 4, checkpointEvery:1000,
    tmdbApi:async params => getJson(tmdbApi + '?' + params),
    onProgress:({index,total,title}) => {
      if (index === 1 || index % 250 === 0 || index === total)
        console.log(`TMDB Xuper ${index}/${total}: ${String(title).slice(0, 100)}`);
    },
    onCheckpoint:async ({processed,total,final}) => {
      await persistCatalog();
      await commitCheckpoint(processed,total);
      console.log(`Saved catalog checkpoint ${processed}/${total}${final ? ' (final)' : ''}.`);
    },
  });
  const info = await stat(catalogPath);
  console.log(JSON.stringify({
    catalog:missingSummary(items,catalog),
    processing:{total:result.total,scanned:result.scanned,attempted:result.attempted,
      changedItems:result.changedItems,fieldsFilled:result.fieldsFilled,markersUpdated:result.markersUpdated,
      skippedCooldown:result.skippedCooldown,unresolved:result.unresolved},
    catalogBytes:info.size,
  }, null, 2));
}

main().catch(error => {
  console.error('Xuper TMDB autofill failed:', error && error.message || 'unknown_error');
  process.exitCode = 1;
});
