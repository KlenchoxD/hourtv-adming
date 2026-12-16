import test from "node:test";
import assert from "node:assert/strict";
import { mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { pathToFileURL } from "node:url";
import { spawnSync } from "node:child_process";
import { findExistingMovie, isDuplicate, readCatalog, writeCatalog } from "./dist/catalog.js";
import { createEpisodeArtworkEnricher } from "./dist/episode-artwork.js";

const still = "https://image.tmdb.org/t/p/w300/one.jpg";
const manual = "https://art.example/manual.jpg";
const season = (number, episodes) => ({ number, episodes });

test("linked series fill only the exact season and episode, preserving existing data", async () => {
  const original = [{ tmdbId: 42, seasons: [
    season(0, [{ number: 1, servers: [{ name: "Primary" }], duration: "25 min" }]),
    season(1, [{ number: 1, poster: manual }, { number: 2, stillUrl: manual },
      { number: 3 }, { number: 4, poster: null }, { number: "Special" }]),
  ] }];
  const calls = [];
  const fill = createEpisodeArtworkEnricher({
    search() { assert.fail("ID link should bypass search"); },
    async season(id, number) { calls.push([id, number]); return new Map(number === 0 ? [[1, still]] : [[1, still], [3, still]]); },
  });
  assert.deepEqual(await fill(original), { updated: 3, preserved: 2, review: 1, missing: 1, errors: 0 });
  assert.deepEqual(calls, [[42, 0], [42, 1]]);
  assert.deepEqual(original[0].seasons[0].episodes[0],
    { number: 1, servers: [{ name: "Primary" }], duration: "25 min", poster: still });
  assert.equal(original[0].seasons[1].episodes[0].poster, manual);
  assert.equal(original[0].seasons[1].episodes[1].stillUrl, manual);
  assert.equal(original[0].seasons[1].episodes[1].poster, manual);
  assert.equal(original[0].seasons[1].episodes[2].poster, still);
  assert.equal(original[0].seasons[1].episodes[3].poster, null);
  assert.equal((await fill(original)).updated, 0);
  assert.deepEqual(calls, [[42, 0], [42, 1]]);
});

test("use a verified English alternate name and reject ambiguity or a different year", async () => {
  const translated = { title: "La ficha local (2017) | Catálogo", originalTitle: "The Original Show",
    seasons: [season(1, [{ number: 1 }])] };
  const ambiguous = { title: "Same Name", year: "2017", seasons: [season(1, [{ number: 1 }])] };
  const remake = { title: "Remake", year: "2017", seasons: [season(1, [{ number: 1 }])] };
  const fill = createEpisodeArtworkEnricher({
    async search(query, year) {
      assert.equal(year, 2017);
      const matching = { id: 1, year: 2017, names: [query] };
      const titles = query === "The Original Show" ? [matching] :
        query === "Same Name" ? [matching, { ...matching, id: 2 }] :
        query === "Remake" ? [{ ...matching, year: 2020 }] : [];
      return { totalPages: 1, titles };
    },
    async season(id, number) {
      assert.deepEqual([id, number], [1, 1]);
      return new Map([[1, still]]);
    },
  });
  assert.deepEqual(await fill([translated, ambiguous, remake]), {
    updated: 1, preserved: 0, missing: 0, review: 2, errors: 0,
  });
  assert.equal(translated.seasons[0].episodes[0].poster, still);
  assert.equal(ambiguous.seasons[0].episodes[0].poster, undefined);
  assert.equal(remake.seasons[0].episodes[0].poster, undefined);
});

test("empty and failed seasons are reported, and extras in the catalog survive writes", async () => {
  const dir = await mkdtemp(join(tmpdir(), "hourtv-artwork-"));
  try {
    const path = join(dir, "catalog.json");
    await writeFile(path, JSON.stringify({ version: 3, movies: [], liveChannels: [{ name: "News" }],
      xuperOverrides: { existing: {} }, sources: [{ name: "Provider" }],
      series: [{ tmdbId: 10, seasons: [season(1, [{ number: 1, poster: null }]), season(2, [{ number: 1 }])] }] }));
    const catalog = await readCatalog(path);
    const fill = createEpisodeArtworkEnricher({
      async search() { assert.fail("linked"); },
      async season(_, number) {
        if (number === 1) return new Map();
        throw new Error("offline");
      },
    });
    assert.deepEqual(await fill(catalog.series), { updated: 0, preserved: 0, missing: 1, review: 1, errors: 1 });
    await writeCatalog(path, catalog);
    assert.deepEqual(JSON.parse(await readFile(path, "utf8")), catalog);
  } finally {
    await rm(dir, { recursive: true, force: true });
  }
});

test("movie matching prioritizes the linked ID and accepts a unique English alias", () => {
  const english = { id: "a", title: "Hope", alternativeTitles: ["Esperanza"], year: "2020" };
  const linked = { id: "b", title: "An unrelated display title", year: "2021", tmdbId: 8 };
  const catalog = { version: 2, series: [], movies: [english, linked] };
  assert.equal(findExistingMovie(catalog, 8, "Esperanza", "2020", "Hope"), linked);
  assert.equal(findExistingMovie(catalog, 7, "L'Espoir", "2020", "Hope"), english);
  assert.equal(findExistingMovie(catalog, 7, "Esperanza", "2021", "Hope"), undefined);
  catalog.movies.push({ id: "c", title: "Esperanza", year: "2020" });
  assert.equal(findExistingMovie(catalog, 7, "Esperanza", "2020", "Hope"), undefined);
  assert.equal(isDuplicate(catalog, 7, "Esperanza", "2020", "Hope"), true);
});

test("the actual automation simulates and then saves both catalogs without losing unrelated sections", async () => {
  const dir = await mkdtemp(join(tmpdir(), "hourtv-artwork-run-"));
  try {
    const catalogPath = join(dir, "catalog.json");
    const snapshotPath = join(dir, "sources.json");
    const statePath = join(dir, "state.json");
    const reportPath = join(dir, "report.json");
    const mockPath = join(dir, "tmdb.mjs");
    await writeFile(mockPath, `
      globalThis.fetch = async input => {
        const { pathname, searchParams } = new URL(input);
        if (searchParams.get("api_key") !== "fake" || !pathname.startsWith("/3/")) throw Error("unexpected request");
        if (pathname === "/3/tv/42/season/1") {
          return Response.json({season_number: 1, episodes: [{episode_number: 2, still_path: "/one.jpg"}]});
        }
        if (["/3/discover/movie", "/3/movie/popular"].includes(pathname)) return Response.json({results: []});
        throw Error("unexpected path");
      };
    `);
    const seed = { version: 2, movies: [], liveChannels: [{ name: "Channel" }],
      series: [{ tmdbId: 42, seasons: [season(1, [
        { number: 1, poster: manual }, { number: 2, servers: [{ name: "Primary" }] },
      ])] }] };
    const original = JSON.stringify(seed);
    await writeFile(catalogPath, original);
    await writeFile(snapshotPath, original);
    const run = (dryRun) => {
      const result = spawnSync(process.execPath, ["--import", pathToFileURL(mockPath).href, "dist/index.js"], {
        encoding: "utf8",
        env: { ...process.env, TMDB_API_KEY: "fake", OWN_CATALOG_URL: "", CONTENT_PROVIDER_API_URL: "",
          CATALOG_PATH: catalogPath, EPISODE_SNAPSHOT_PATH: snapshotPath, STATE_PATH: statePath, REPORT_PATH: reportPath,
          DRY_RUN: String(dryRun), FORCE_REFRESH: "false" },
      });
      assert.equal(result.status, 0, result.stderr || result.stdout);
    };
    run(true);
    assert.equal(await readFile(catalogPath, "utf8"), original);
    assert.equal(await readFile(snapshotPath, "utf8"), original);
    assert.equal(JSON.parse(await readFile(reportPath, "utf8")).episodeArtwork.updated, 2);
    run(false);
    for (const path of [catalogPath, snapshotPath]) {
      const saved = JSON.parse(await readFile(path, "utf8"));
      assert.deepEqual(saved.liveChannels, seed.liveChannels);
      assert.deepEqual(saved.series[0].seasons[0].episodes, [
        { number: 1, poster: manual }, { number: 2, servers: [{ name: "Primary" }], poster: still },
      ]);
    }
    assert.ok(JSON.parse(await readFile(statePath, "utf8")).episodeArtworkLastCheckedAt);
    run(false);
    assert.equal(JSON.parse(await readFile(reportPath, "utf8")).episodeArtwork.updated, 0);
  } finally {
    await rm(dir, { recursive: true, force: true });
  }
});
