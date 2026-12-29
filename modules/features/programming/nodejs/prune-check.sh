#!/usr/bin/env bash
# Feature-test fixture for the pnpm-store-prune timer: a static npm registry on
# localhost, one entry in use and one unused per cache, then assertions.
# Usage: prune-check.sh setup | pruned
set -euo pipefail

W="$HOME/prune-check"
REG=http://127.0.0.1:4873
export PNPM_CONFIG_REGISTRY="$REG" npm_config_update_notifier=false

publish() {
  local name="$1" src="$W/src/$1"
  mkdir -p "$src" "$W/registry/-"
  printf '#!/usr/bin/env node\nconsole.log("MARKER-%s")\n' "$name" >"$src/index.js"
  printf '{"name":"%s","version":"1.0.0","bin":{"%s":"index.js"},"main":"index.js"}\n' \
    "$name" "$name" >"$src/package.json"
  (cd "$src" && npm pack --silent --pack-destination "$W/registry/-" >/dev/null)
  node -e '
    const fs = require("fs"), crypto = require("crypto");
    const [dir, name, reg] = process.argv.slice(1);
    const tgz = fs.readFileSync(`${dir}/-/${name}-1.0.0.tgz`);
    const hash = (a, e) => crypto.createHash(a).update(tgz).digest(e);
    const old = "2020-01-01T00:00:00.000Z";
    fs.writeFileSync(`${dir}/${name}`, JSON.stringify({
      name, "dist-tags": { latest: "1.0.0" }, modified: old,
      time: { created: old, modified: old, "1.0.0": old },
      versions: { "1.0.0": {
        name, version: "1.0.0", bin: { [name]: "index.js" },
        dist: { tarball: `${reg}/-/${name}-1.0.0.tgz`,
                shasum: hash("sha1", "hex"),
                integrity: "sha512-" + hash("sha512", "base64") },
      } },
    }));
  ' "$W/registry" "$name" "$REG"
}

serve() {
  node -e '
    const fs = require("fs"), path = require("path");
    require("http").createServer((req, res) => {
      fs.readFile(path.join(process.argv[1], decodeURIComponent(req.url)), (err, body) => {
        res.statusCode = err ? 404 : 200;
        res.end(body);
      });
    }).listen(4873, "127.0.0.1");
  ' "$W/registry" &
  SERVER=$!
  trap 'kill $SERVER' EXIT
  until (exec 3<>/dev/tcp/127.0.0.1/4873) 2>/dev/null; do sleep 0.2; done
}

# The pnpm store file that holds a package's index.js.
in_store() { grep -rlq "MARKER-$1" "$HOME/.local/share/pnpm/store"; }

project() {
  mkdir -p "$W/$1"
  printf '{"name":"%s","version":"1.0.0","dependencies":{"%s":"1.0.0"}}\n' \
    "$1" "$2" >"$W/$1/package.json"
  (cd "$W/$1" && pnpm install --silent)
}

dlx_dir() { dirname "$(grep -l "\"$1\"" "$HOME"/.cache/pnpm/dlx/*/*/package.json | head -n1)"; }

age() { # <days> <dlx package>
  local prepare
  prepare=$(dlx_dir "$2")
  touch -h -d "$1 days ago" "$(dirname "$prepare")" "$(dirname "$prepare")/pkg"
  echo "$(dirname "$prepare")" >"$W/dlx-$2"
}

setup() {
  for name in kept-dep gone-dep recent-tool stale-tool; do publish "$name"; done
  serve

  project kept kept-dep
  project gone gone-dep
  rm -rf "$W/gone"

  # A dlx entry from two days ago may belong to a server that still runs.
  pnpm dlx recent-tool >/dev/null
  pnpm dlx stale-tool >/dev/null
  age 2 recent-tool
  age 40 stale-tool

  in_store kept-dep
  in_store gone-dep
}

pruned() {
  # What no project links goes, what one links stays.
  ! in_store gone-dep || exit 1
  in_store kept-dep
  test -d "$(cat "$W/dlx-recent-tool")"
  test ! -e "$(cat "$W/dlx-stale-tool")"
  test "$(cd "$W/kept" && node -e 'require("kept-dep")')" = MARKER-kept-dep


  # No registry from here on: the next installs come from the caches.
  rm -rf "$W/kept/node_modules"
  (cd "$W/kept" && pnpm install --silent --offline --frozen-lockfile)
  test "$(cd "$W/kept" && node -e 'require("kept-dep")')" = MARKER-kept-dep
}

"$1"
