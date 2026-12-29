// Reduces the built t3code tree to what it loads at run time.
//
//   node prune-runtime.mjs <built source tree>
//
// `vp pack` inlines every dependency except the ones upstream lists as runtime
// externals (scripts/lib/*-external-packages.ts); its own releases install only
// those. This keeps the same roots plus their production dependencies from
// pnpm's virtual store, and fails if a bundle's import that resolved before the
// prune no longer does. Nothing here names a dependency to keep or drop, so a
// version bump that changes them needs no edit.
import * as fs from "node:fs";
import { createRequire, isBuiltin } from "node:module";
import * as path from "node:path";
import { pathToFileURL } from "node:url";

const root = fs.realpathSync(process.argv[2]);
const modulesDir = path.join(root, "node_modules");
const store = path.join(modulesDir, ".pnpm");
const upstream = (file) => import(pathToFileURL(path.join(root, "scripts/lib", file)).href);
const cli = await upstream("cli-external-packages.ts");
const desktop = await upstream("desktop-external-packages.ts");
const apps = [
  {
    dir: path.join(root, "apps/server"),
    bundle: path.join(root, "apps/server/dist"),
    select: cli.selectCliRuntimeExternalDependencies,
    isExternal: cli.isRuntimeExternalCliDependency,
  },
  {
    dir: path.join(root, "apps/desktop"),
    bundle: path.join(root, "apps/desktop/dist-electron"),
    select: desktop.selectDesktopRuntimeExternalDependencies,
    isExternal: desktop.isDesktopRuntimeExternalDependency,
  },
];

const failIfAny = (message, items) => {
  if (items.length === 0) return;
  console.error([`prune-runtime: ${message}`, ...items].join("\n  "));
  process.exit(1);
};
const readManifest = (dir) => JSON.parse(fs.readFileSync(path.join(dir, "package.json"), "utf8"));

function* walk(dir) {
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    const file = path.join(dir, entry.name);
    yield { file, entry };
    if (entry.isDirectory() && fs.existsSync(file)) yield* walk(file);
  }
}
const isScript = ({ entry }) => entry.isFile() && /\.[cm]?js$/.test(entry.name);

// Node's lookup of a package directory, confined to the tree.
const findPackage = (name, from) => {
  for (let dir = from; dir.startsWith(root); dir = path.dirname(dir)) {
    const candidate = path.join(dir, "node_modules", name);
    if (fs.existsSync(candidate)) return fs.realpathSync(candidate);
  }
};

const acorn = createRequire(path.join(root, "apps/desktop/package.json"))("acorn");
const parse = (file) => {
  const options = { ecmaVersion: "latest", allowHashBang: true, allowReturnOutsideFunction: true };
  const code = fs.readFileSync(file, "utf8");
  try {
    return acorn.parse(code, { ...options, sourceType: "module" });
  } catch {
    return acorn.parse(code, { ...options, sourceType: "script" });
  }
};
const packageName = (node) => {
  const id = node?.type === "TemplateLiteral" ? node.quasis[0].value.cooked : node?.value;
  if (typeof id !== "string" || isBuiltin(id)) return undefined;
  return /^(@[\w.-]+\/[\w.-]+|[a-z0-9][\w.-]*)(\/|$)/i.exec(id)?.[1];
};
// The packages a script loads by name. A minifier renames the result of
// `createRequire(...)`, so a call to anything but `require` counts only when
// its first argument is one of the packages the bundler left out.
const loadsOf = (file, isExternal) => {
  const names = new Set();
  const pending = [parse(file)];
  while (pending.length > 0) {
    const node = pending.pop();
    if (/^(Import(Declaration|Expression)|Export(Named|All)Declaration)$/.test(node.type))
      names.add(packageName(node.source));
    if (node.type === "CallExpression") {
      const name = packageName(node.arguments[0]);
      if (node.callee.name === "require" || (name && isExternal(name))) names.add(name);
    }
    for (const value of Object.values(node))
      if (value && typeof value === "object") pending.push(value);
  }
  names.delete(undefined);
  return names;
};

// 1. The packages to keep: the externals and their production dependencies.
const kept = new Set();
const missing = [];
const keep = (name, from, optional) => {
  const dir = findPackage(name, from);
  if (!dir) {
    if (!optional) missing.push(`${name}, needed by ${from}`);
    return;
  }
  if (kept.has(dir)) return;
  kept.add(dir);
  const { dependencies, optionalDependencies, peerDependencies } = readManifest(dir);
  for (const dependency of Object.keys({ ...dependencies, ...optionalDependencies }))
    keep(dependency, dir, dependency in (optionalDependencies ?? {}));
  // Peers are often there for their types alone (typescript); follow the ones
  // the package's code loads.
  const peers = Object.keys(peerDependencies ?? {});
  if (peers.length === 0) return;
  const loaded = new Set();
  for (const item of walk(dir))
    if (isScript(item)) for (const load of loadsOf(item.file, () => false)) loaded.add(load);
  for (const peer of peers) if (loaded.has(peer)) keep(peer, dir, true);
};
for (const app of apps) {
  app.roots = Object.keys(app.select(readManifest(app.dir).dependencies));
  failIfAny("upstream lists no runtime externals for", app.roots.length ? [] : [app.dir]);
  for (const name of app.roots) keep(name, app.dir, false);
}
failIfAny("runtime dependencies are not installed:", missing);

// 2. What the bundles load. `client/` is skipped: browsers run it, Node does not.
const loads = [];
for (const app of apps)
  for (const entry of fs.readdirSync(app.bundle, { withFileTypes: true })) {
    const file = path.join(app.bundle, entry.name);
    if (!isScript({ entry })) continue;
    for (const name of loadsOf(file, app.isExternal))
      // Electron provides the module of that name itself.
      if (name !== "electron" && findPackage(name, app.dir)) loads.push({ name, dir: app.dir, file });
  }
failIfAny("found no imports in the bundles of", loads.length ? [] : [root]);

// 3. Drop the other packages, then every link and directory left without a use.
const keptEntries = new Set([...kept].map((dir) => path.relative(store, dir).split(path.sep)[0]));
for (const entry of fs.readdirSync(store))
  if (entry !== "node_modules" && !keptEntries.has(entry))
    fs.rmSync(path.join(store, entry), { recursive: true });
const cleanLinks = (dir, isKept) => {
  for (const { file, entry } of [...walk(dir)].reverse()) {
    if (entry.name === ".bin") fs.rmSync(file, { recursive: true });
    else if (entry.isSymbolicLink() && !(fs.existsSync(file) && isKept(file))) fs.unlinkSync(file);
    else if (entry.isDirectory() && fs.readdirSync(file).length === 0) fs.rmdirSync(file);
  }
};
cleanLinks(modulesDir, (file) => kept.has(fs.realpathSync(file)));
for (const app of apps) {
  const links = path.join(app.dir, "node_modules");
  cleanLinks(links, (file) => app.roots.includes(path.relative(links, file)));
}

// 4. Drop prebuilt binaries of other platforms (`<os>-<arch>` or `<os>/<arch>`
// directories without code) and source maps. Upstream ships neither, and
// nothing turns source maps on at run time.
const isForeign = (dir) => {
  const [parent, name] = dir.split(path.sep).slice(-2);
  const oses = ["darwin", "linux", "win32", "win10"];
  const [os, arch] = oses.includes(parent) ? [parent, name] : name.split("-");
  if (!oses.includes(os)) return false;
  return os !== process.platform || (["x64", "arm64"].includes(arch) && arch !== process.arch);
};
const holdsCode = (dir) => [...walk(dir)].some(({ file }) => /\.([cm]?js|json)$/.test(file));
for (const { file, entry } of walk(modulesDir))
  if (entry.isDirectory() && isForeign(file) && !holdsCode(file))
    fs.rmSync(file, { recursive: true });
for (const dir of [modulesDir, ...apps.map((app) => app.bundle)])
  for (const { file, entry } of walk(dir))
    if (entry.isFile() && entry.name.endsWith(".map")) fs.unlinkSync(file);

// 5. Whatever the bundles could load before, they still can.
failIfAny(
  "the prune removed packages the bundles load:",
  loads
    .filter(({ name, dir }) => !findPackage(name, dir))
    .map(({ name, file }) => `${name}, from ${path.relative(root, file)}`),
);
console.log(`prune-runtime: kept ${kept.size} packages, checked ${loads.length} imports`);
