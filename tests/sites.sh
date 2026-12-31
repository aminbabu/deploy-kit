#!/usr/bin/env bash
# Tests of sites.sh. With nginx on this machine, everything runs for real in a temporary folder:
# ssh, sudo and systemctl are stand-ins, and nginx listens on two free ports of this machine only.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(cd "$(mktemp -d)" && pwd -P)"
PASS=0 FAIL=0
ok() { # label command...
  local label="$1"; shift
  if "$@" >"$T/out" 2>&1; then printf '  PASS: %s\n' "$label"; PASS=$((PASS + 1))
  else printf '  FAIL: %s\n' "$label" >&2; sed 's/^/        /' "$T/out" | tail -12 >&2; FAIL=$((FAIL + 1)); fi
}
# label, words, command...: it fails, and says why
refuses() {
  local label="$1" words="$2"; shift 2
  if "$@" >"$T/said" 2>&1; then printf '  FAIL: %s (it did not fail)\n' "$label" >&2; FAIL=$((FAIL + 1)); return; fi
  if grep -qF -- "$words" "$T/said"; then printf '  PASS: %s\n' "$label"; PASS=$((PASS + 1))
  else printf '  FAIL: %s\n' "$label" >&2; sed 's/^/        /' "$T/said" | tail -8 >&2; FAIL=$((FAIL + 1)); fi
}
sites() { bash "$ROOT/sites.sh" -c "$T/work/sites.conf" "$@" </dev/null; }
server() { bash "$T/srv/web/sites/kit/sites.sh" "$@"; }
conf() { # extra lines
  mkdir -p "$T/work"
  printf '%s\n' PROJECT=test-docs SERVER=box "REMOTE_DIR=$T/srv/web/sites" "CERT=$T/srv/c.pem" "KEY=$T/srv/c.key" \
    "HTTP_PORT=$P1" "HTTPS_PORT=$P2" "$@" >"$T/work/sites.conf"
}
site() { # name text
  mkdir -p "$T/work/$1/guide"
  echo "<h1>$2</h1>" >"$T/work/$1/index.html"; echo "<h1>$2 guide</h1>" >"$T/work/$1/guide/index.html"
  echo "not here: $1" >"$T/work/$1/404.html"; echo "# ব" >"$T/work/$1/guide/index.md"; echo x >"$T/work/$1/.hidden"
}
P1=$((20000 + RANDOM % 20000)) P2=$((P1 + 1))
A="a.example.test  a" B="b.example.test  b"

echo "1. Settings"
site a one; site b one
conf "$A" "$A"; refuses "an address twice" "there twice" sites push
conf "$A" "b.example.test ../b"; refuses "a folder outside" "not a folder below" sites push
conf "$A" 'b.example.test b;id'; refuses "a command as folder" "not a folder below" sites push
conf "$A" 'KEEPP=1'; refuses "an unknown setting" "unknown setting KEEPP" sites push
conf "$A" 'REMOTE_DIR=/'; refuses "the root as folder" "REMOTE_DIR" sites push
conf "$A" 'PROJECT=a--b'; refuses "a name with two dashes" "PROJECT" sites push
conf; refuses "no sites" "names no site" sites push
conf "$A" 'c.example.test c'; refuses "a site that was not built" "no index.html" sites push
conf "$A" 'BUILD=exit 3'; refuses "a build that fails" "Nothing was uploaded" sites push
conf "$A" 'KEEP=1'; refuses "too few versions to go back" "KEEP" sites push
conf "$A" 'KEEP=x'; refuses "no number of versions" "KEEP" sites push
ok "only prune deletes, in one place" test "$(grep -cE '(^|[^a-z-])(rm|rmdir|unlink|shred)( |$)|-delete' "$ROOT/sites.sh")" = 1

if ! command -v nginx >/dev/null 2>&1; then
  printf '\nnginx is not here: the other tests were left out.\nSummary: %d passed, %d failed\n' "$PASS" "$FAIL"
  ((FAIL == 0)); exit
fi

# macOS has LibreSSL, which cannot compare a certificate with an address. Homebrew's nginx brings OpenSSL.
[[ -d /opt/homebrew/opt/openssl@3/bin ]] && PATH="/opt/homebrew/opt/openssl@3/bin:$PATH"

# --- a server in a folder -----------------------------------------------------
NGINX="$(command -v nginx)"
mkdir -p "$T/bin" "$T/srv/web/sites" "$T/srv/avail" "$T/srv/on" "$T/srv/logs"
cat >"$T/srv/nginx.conf" <<C
worker_processes 1; pid $T/srv/pid; error_log $T/srv/logs/error.log;
events { worker_connections 64; }
http { access_log off; types { text/html html; text/css css; }
  client_body_temp_path $T/srv/t1; proxy_temp_path $T/srv/t2; fastcgi_temp_path $T/srv/t3; uwsgi_temp_path $T/srv/t4; scgi_temp_path $T/srv/t5;
  include $T/srv/on/*; }
C
printf '#!/bin/sh\nexec "$@"\n' >"$T/bin/sudo"
printf '#!/bin/sh\nexec %s -c %s "$@"\n' "$NGINX" "$T/srv/nginx.conf" >"$T/bin/nginx"
printf '#!/bin/sh\necho "$@" >>%s\nexec nginx -s reload\n' "$T/srv/reloads" >"$T/bin/systemctl"
printf '#!/bin/sh\nwhile [ "$1" = -o ]; do shift 2; done\n[ "$1" = box ] || exit 9\n[ -e %s ] && { cat >/dev/null; exit 255; }\nexec bash -c "$2"\n' "$T/broken" >"$T/bin/ssh"
chmod +x "$T"/bin/*
export PATH="$T/bin:$PATH" DP_NGINX_AVAIL="$T/srv/avail" DP_NGINX_ENABLED="$T/srv/on"
cert() { # names
  openssl req -x509 -newkey rsa:2048 -nodes -days "${2:-90}" -subj /CN=test -addext "subjectAltName=$1" -keyout "$T/srv/c.key" -out "$T/srv/c.pem" 2>/dev/null
}
cert "DNS:*.example.test"
# Another app on the same server.
printf 'server { listen %s; server_name map.example.test\n  taken.example.test; return 200 map; }\n' "$P1" >"$T/srv/avail/map"
ln -s "$T/srv/avail/map" "$T/srv/on/map"
get() { curl -sk --max-time 5 --resolve "$1:$P2:127.0.0.1" "https://$1:$P2$2" "${@:3}"; }
is() { [[ "$(get "$1" "$2")" == "$3" ]] || { echo "got: $(get "$1" "$2")"; return 1; }; }
code() { [[ "$(get "$1" "$2" -o /dev/null -w '%{http_code}')" == "$3" ]]; }
head_has() { get "$1" "$2" -D - -o /dev/null | tr -d '\r' | grep -qix -- "$3"; }
map_lives() { [[ "$(curl -s -H 'Host: map.example.test' "http://127.0.0.1:$P1/")" == map ]]; }
now() { readlink "$T/srv/web/sites/current"; }

echo "2. The first time"
nginx || exit 1
trap 'nginx -s stop 2>/dev/null' EXIT
conf "$A" "$B" 'BUILD=echo built > built'
ok "push" sites push
ok "the build ran where the sites are" test -s "$T/work/built"
ok "the server is not told where it is or how to build" bash -c "! grep -E '^(SERVER|BUILD|FROM)=' '$T/srv/web/sites/kit/sites.conf'"
ok "nothing in nginx yet" bash -c "! ls '$T/srv/on' | grep test-docs"
cert "DNS:a.example.test"; refuses "a certificate that misses an address" "does not cover b.example.test" server setup
cert "DNS:*.example.test"
ok "setup" server setup
ok "a front page" is a.example.test / "<h1>one</h1>"
ok "each address has its own" is b.example.test /guide/ "<h1>one guide</h1>"
ok "a wrong address is a 404" code a.example.test /nothing 404
ok "with the page of that site" is b.example.test /nothing "not here: b"
ok "no / at the end: sent on, on the same address" head_has a.example.test /guide "location: /guide/"
ok "Markdown opens, in the right letters" head_has a.example.test /guide/index.md "content-type: text/markdown; charset=utf-8"
ok "hidden files stay hidden" code a.example.test /.hidden 404
ok "safe headers, on a 404 too" head_has a.example.test /nothing "x-content-type-options: nosniff"
ok "http goes to https" bash -c "curl -sI -H 'Host: a.example.test' http://127.0.0.1:$P1/x | tr -d '\r' | grep -qix 'location: https://a.example.test:$P2/x'"
ok "the other app is as before" map_lives

echo "3. New versions"
v1="$(now)"; sleep 1; site a two; site b two
ok "push a second version" sites push --no-build
ok "it is online at once" is a.example.test / "<h1>two</h1>"
ok "rollback" sites rollback
ok "the first version again, on every site" is b.example.test / "<h1>one</h1>"
ok "rollback again goes forward" sites rollback
ok "the second version" is a.example.test / "<h1>two</h1>"
v2="$(now)"; sleep 1
touch "$T/broken"; refuses "a connection that breaks" "The sites are as before" sites push --no-build
mv "$T/broken" "$T/mended"
ok "changes nothing" test "$(now)" = "$v2"
ok "and keeps the first version" test -d "$T/srv/web/sites/$v1"

rel="$T/srv/web/sites/releases"
count() { ls "$rel" | grep -cE '^[0-9]{8}-[0-9]{6}$'; }
ok "without KEEP every version stays" test "$(count)" = 2
mkdir -p "$rel"/2020010{1,2,3}-000000/a "$rel/20200104-000000.part" "$rel/notes" "$T/elsewhere"
echo x >"$T/elsewhere/file"; ln -s "$T/elsewhere" "$rel/20200105-000000"
# An old version is online: the next push makes it the one to go back to.
ln -sfn "releases/20200102-000000" "$T/srv/web/sites/current"
sleep 1; conf "$A" "$B" KEEP=3; ok "push with KEEP" sites push --no-build
ok "the newest three stay" test "$(count)" -ge 3 -a -d "$rel/$(basename "$(now)")" -a -d "$rel/$(basename "$v2")" -a -d "$rel/$(basename "$v1")"
ok "and the one that rollback goes to" test -d "$rel/20200102-000000"
ok "older ones are gone" test ! -e "$rel/20200101-000000" -a ! -e "$rel/20200103-000000"
ok "nothing else is touched" test -d "$rel/20200104-000000.part" -a -d "$rel/notes" -a -L "$rel/20200105-000000" -a -s "$T/elsewhere/file"
ok "the new version is online" is a.example.test / "<h1>two</h1>"
mv "$rel/notes" "$rel/20200105-000000" "$T/"
v2="$(now)"; sleep 1

echo "4. Another address later"
site c three; conf "$A" "$B" "c.example.test c"
refuses "push says that nginx must know it" "Run setup on the server" sites push --no-build
ok "the sites went back" is a.example.test / "<h1>two</h1>"
new="$(ls -d "$T"/srv/web/sites/releases/*/ | grep -v part | sort | tail -1)"
ok "setup from the new version" bash "${new}kit/sites.sh" setup
sleep 1
ok "push again" sites push --no-build
ok "the new address answers" is c.example.test / "<h1>three</h1>"

echo "5. What belongs to others"
site d x; conf "$A" "$B" "c.example.test c" "taken.example.test d"
sleep 1; sites push --no-build >/dev/null 2>&1
new="$(ls -d "$T"/srv/web/sites/releases/*/ | grep -v part | sort | tail -1)"
refuses "an address of another app" "taken.example.test is already in" bash "${new}kit/sites.sh" setup
before="$(cat "$T"/srv/avail/test-docs--* | cksum)"; reloads="$(wc -l <"$T/srv/reloads")"
sed -i.bak 's/index index.html;/indexx index.html;/' "$T/srv/web/sites/kit/nginx/static-site.conf.template"
refuses "files that nginx refuses" "The old ones are back" server setup
ok "the old files are back" test "$(cat "$T"/srv/avail/test-docs--* | cksum)" = "$before"
ok "nginx was not reloaded" test "$(wc -l <"$T/srv/reloads")" = "$reloads"
ok "nginx is content" nginx -t
echo "broken" >"$T/srv/on/zz"; refuses "a problem from before" "nginx has a problem already" server setup
mv "$T/srv/on/zz" "$T/zz"
echo "# by hand" >"$T/srv/avail/test-docs--x.conf"; refuses "a file with our name from someone else" "is not from sites.sh" server setup
mv "$T/srv/avail/test-docs--x.conf" "$T/x"

echo "6. Remove"
refuses "remove asks first" "Nothing was changed" bash -c "echo n | bash '$T/srv/web/sites/kit/sites.sh' remove"
ok "remove" bash -c "echo y | bash '$T/srv/web/sites/kit/sites.sh' remove"
ok "no file of ours is left in nginx" bash -c "! ls '$T/srv/on' '$T/srv/avail' | grep test-docs"
ok "the files stay" test -s "$T/srv/web/sites/current/a.example.test/index.html"
ok "the other app is as before" map_lives

printf '\nSummary: %d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
