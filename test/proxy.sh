#!/usr/bin/env bash

set -euo pipefail

repo_root=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
test_tmp=$(mktemp -d "${TMPDIR:-/tmp}/dotfiles-proxy-test.XXXXXX")
test_tmp=$(CDPATH= cd -P -- "$test_tmp" && pwd)
trap 'rm -rf -- "$test_tmp"' EXIT HUP INT TERM

fake_bin=$test_tmp/bin
scripts=$test_tmp/scripts
home=$test_tmp/home
root=$test_tmp/root
log=$test_tmp/log
output=$test_tmp/output
environment_file=$home/.config/dotfiles/proxy.sh
installed_program=$root/etc/dotfiles/dotfiles-proxy-system
docker_config=$home/.docker/config.json
PROXY_URL=http://proxy.test:3128
OTHER_PROXY_URL=http://192.168.1.5:8080
tests=0

fail() {
  printf 'not ok - %s\n' "$*" >&2
  [ ! -f "$output" ] || sed 's/^/  | /' "$output" >&2
  exit 1
}

pass() {
  tests=$((tests + 1))
  printf 'ok %d - %s\n' "$tests" "$*"
}

write_fake() {
  cat >"$fake_bin/$1"
  chmod +x "$fake_bin/$1"
}

mkdir -p "$fake_bin" "$scripts" "$home" "$root/etc/apt/apt.conf.d"
cp "$repo_root/bin/dotfiles-proxy" "$scripts"
# The root part ignores the environment on purpose, so its paths are edited.
sed -e "s#^SYSTEM_ROOT=.*#SYSTEM_ROOT=$root#" \
  -e "s#^PATH=.*#PATH=$fake_bin:/usr/bin:/bin#" \
  "$repo_root/bin/dotfiles-proxy-system" >"$scripts/dotfiles-proxy-system"

write_fake uname <<'FAKE'
#!/bin/sh
printf '%s\n' "$TEST_OS"
FAKE
write_fake sudo <<'FAKE'
#!/bin/sh
printf 'sudo %s\n' "$*" >>"$TEST_LOG"
[ "$1" != -n ] || shift
exec "$@"
FAKE
# The real owner of the test's directories is the tester, not root.
write_fake ls <<'FAKE'
#!/bin/sh
for path do :; done
if [ "$path" = "${TEST_UNSAFE_DIRECTORY:-}" ]; then
  printf '%s 0 0 Jan 1 00:00 %s\n' "$TEST_UNSAFE_LISTING" "$path"
else
  printf 'drwxr-xr-x 2 0 0 0 Jan 1 00:00 %s\n' "$path"
fi
FAKE
ln -s "$(command -v jq)" "$fake_bin/jq"
write_fake visudo <<'FAKE'
#!/bin/sh
[ -z "${TEST_BAD_RULE:-}" ]
FAKE
write_fake install <<'FAKE'
#!/bin/sh
while [ "$#" -gt 2 ]; do
  [ "$1" != -m ] || mode=$2
  shift 2
done
cp "$1" "$2" && chmod "$mode" "$2"
FAKE
write_fake curl <<'FAKE'
#!/bin/sh
printf 'curl proxy=%s\n' "$https_proxy" >>"$TEST_LOG"
[ -z "${TEST_DEAD_PROXY:-}" ]
FAKE
write_fake systemctl <<'FAKE'
#!/bin/sh
for unit do :; done
case "$1" in
  is-active) case " ${TEST_ACTIVE:-} " in *" $unit "*) ;; *) exit 3 ;; esac ;;
  restart)
    [ -z "${TEST_RESTART_FAILS:-}" ] || exit 1
    printf 'restart %s\n' "$unit" >>"$TEST_LOG"
    ;;
esac
FAKE
write_fake launchctl <<'FAKE'
#!/bin/sh
[ "$1" != kickstart ] || printf 'restart %s\n' "$3" >>"$TEST_LOG"
FAKE
write_fake orbctl <<'FAKE'
#!/bin/sh
[ "$TEST_OS" = Darwin ] || exit 1
case "$2" in
  get)
    if [ -e "$TEST_LOG.orb-$3" ]; then
      cat "$TEST_LOG.orb-$3"
    elif [ "$3" = network_proxy ]; then
      printf 'auto\n'
    else
      printf '\n'
    fi
    ;;
  set)
    printf 'orbctl %s=%s\n' "$3" "$4" >>"$TEST_LOG"
    printf '%s\n' "$4" >"$TEST_LOG.orb-$3"
    ;;
esac
FAKE

run_proxy() {
  env HOME="$home" PATH="$fake_bin:/usr/bin:/bin" TEST_LOG="$log" \
    TEST_OS="${TEST_OS:-Linux}" DOTFILES_SYSTEM_ROOT="$root" \
    sh "$scripts/dotfiles-proxy" "$@" >"$output" 2>&1
}

forget_orbstack() { rm -f "$log".orb-*; }
mv "$fake_bin/orbctl" "$test_tmp/orbctl"

for bad_value in '' ftp://h:1 https://h:1 http://h http://h: http://:1 http://h:0 \
  http://h:65536 http://h:080 http://u:p@h:1 http://h:1/ http://h:1:2 \
  http://-h:1 http://h-:1 http://a..b:1 'http://h:1 x' 'http://$(x):1' 'http://h":1' \
  $'http://h:1\nx' $'x\nhttp://h:1' ON; do
  for program in dotfiles-proxy dotfiles-proxy-system; do
    if env HOME="$home" PATH="$fake_bin:/usr/bin:/bin" TEST_LOG="$log" TEST_OS=Linux \
      DOTFILES_SYSTEM_ROOT="$root" sh "$scripts/$program" "$bad_value" >"$output" 2>&1; then
      fail "$program must refuse: $bad_value"
    fi
  done
done
[ ! -e "$log" ] && [ -z "$(find "$home" "$root" -type f)" ] ||
  fail 'a refused value must change nothing'
pass 'anything but http://host:port or off is refused by both programs'

! run_proxy "$PROXY_URL" || fail 'a missing root part must stop the run'
grep -q -- '--install' "$output" || fail 'the missing step must be named'
! TEST_BAD_RULE=1 run_proxy --install || fail 'a bad sudoers rule must stop the install'
[ -z "$(find "$root" -type f)" ] || fail 'a bad sudoers rule must install nothing'
for unsafe_directory in "$root" "$root/etc" "$root/etc/dotfiles"; do
  mkdir -p "$root/etc/dotfiles"
  for listing in 'drwxr-xr-x 2 501' 'drwxrwxr-x 2 0' 'drwxr-xrwx 2 0' 'drwxrwxrwt 2 0'; do
    : >"$log"
    ! TEST_UNSAFE_DIRECTORY=$unsafe_directory TEST_UNSAFE_LISTING=$listing run_proxy --install ||
      fail "must refuse $unsafe_directory with $listing"
    grep -qF "$unsafe_directory " "$output" || fail 'the directory must be named'
    [ ! -s "$log" ] || fail 'an unsafe directory must stop the install before sudo'
  done
done
rmdir "$root/etc/dotfiles"
mv "$fake_bin/ls" "$test_tmp/ls"
! run_proxy --install || fail "the real listing of a user's directory must be refused"
grep -qF "$root/etc " "$output" || fail 'the directory must be named'
mv "$test_tmp/ls" "$fake_bin/ls"
[ -z "$(find "$root" -type f)" ] || fail 'an unsafe directory must install nothing'
pass 'the root part is not installed below a directory others can change'

run_proxy --install || fail '--install must succeed'
[ "$(cat "$root/etc/sudoers.d/dotfiles-proxy")" = \
  "$(id -un) ALL=(root) NOPASSWD: $installed_program" ] ||
  fail 'the rule must allow this one program'
cmp -s "$scripts/dotfiles-proxy-system" "$installed_program" || fail 'the program is missing'
if command -v visudo >/dev/null 2>&1; then
  visudo -c -f "$root/etc/sudoers.d/dotfiles-proxy" >/dev/null 2>&1 ||
    fail 'the real visudo must accept the rule'
fi
pass '--install checks the sudoers rule before installing it'

: >"$log"
! TEST_DEAD_PROXY=1 run_proxy "$PROXY_URL" || fail 'a dead proxy must be refused'
[ ! -e "$environment_file" ] && ! grep -q '^sudo' "$log" ||
  fail 'a dead proxy must change nothing'
pass 'a proxy that does not answer changes nothing'

: >"$log"
TEST_ACTIVE='docker.service tailscaled.service' run_proxy "$PROXY_URL" ||
  fail 'setting a proxy must succeed'
[ "$(grep '^restart' "$log")" = $'restart docker.service\nrestart tailscaled.service' ] ||
  fail 'both daemons must restart, tailscaled last'
grep -qxF "Acquire::https::Proxy \"$PROXY_URL\";" \
  "$root/etc/apt/apt.conf.d/95dotfiles-proxy" || fail 'apt must get the proxy'
for service in docker tailscaled; do
  drop_in=$root/etc/systemd/system/$service.service.d/dotfiles-proxy.conf
  [ "$(head -n 1 "$drop_in")" = '[Service]' ] || fail "$service needs a unit section"
  grep -qxF "Environment=\"HTTPS_PROXY=$PROXY_URL\"" "$drop_in" ||
    fail "$service must get the proxy"
  grep -q '^Environment="NO_PROXY=.*100.64.0.0/10.*\.ts\.net' "$drop_in" ||
    fail "$service must reach the tailnet directly"
done
pass 'apt, Docker, and tailscaled get the proxy'

: >"$log"
run_proxy --check "$PROXY_URL" || fail '--check must accept the current value'
! run_proxy --check off || fail '--check must see a difference'
run_proxy "$PROXY_URL" || fail 'repeating the value must succeed'
[ ! -s "$log" ] || fail 'repeating the value must do nothing'
pass 'repeating the value does nothing'

if command -v zsh >/dev/null 2>&1; then
  # A pane of a server that started before the change still has the old value.
  shell_sees() {
    env -i HOME="$home" PATH="$PATH" https_proxy=http://stale:1 ALL_PROXY=http://stale:1 \
      zsh -c 'printf "%s|%s|%s\n" "${https_proxy-}" "${ALL_PROXY-}" "${no_proxy-}"'
  }
  case "$(shell_sees)" in
    "$PROXY_URL||localhost,127.0.0.1,"*,100.64.0.0/10,.ts.net,\*.ts.net) ;;
    *) fail "a non-interactive zsh must get the proxy, got: $(shell_sees)" ;;
  esac
  rm "$home/.zshenv"
  ln -s "$repo_root/zshenv" "$home/.zshenv"
  case "$(shell_sees)" in
    "$PROXY_URL||"*) ;;
    *) fail "the linked zshenv must load the proxy, got: $(shell_sees)" ;;
  esac
  printf '#!/bin/sh\nprintf "%%s\\n" "${https_proxy-}"\n' >"$fake_bin/claude"
  chmod +x "$fake_bin/claude"
  alias_sees() {
    env -i HOME="$1" PATH="$fake_bin:$PATH" EDITOR=vi VISUAL=vi TEST_OS=Linux \
      zsh -f -c "setopt aliases; source '$repo_root/aliases'; [ ! -f ~/.zshenv ] || source ~/.zshenv; eval claude"
  }
  [ "$(alias_sees "$home")" = "$PROXY_URL" ] || fail 'aliases must leave the proxy alone'
  [ "$(alias_sees "$test_tmp/other-home")" = http://127.0.0.1:6152 ] ||
    fail 'aliases must stay as they were on other machines'
fi
pass 'every zsh gets the proxy, over a stale environment and through aliases'

: >"$log"
! TEST_ACTIVE=docker.service TEST_RESTART_FAILS=1 run_proxy "$OTHER_PROXY_URL" ||
  fail 'a failed restart must be reported'
TEST_ACTIVE=docker.service run_proxy "$OTHER_PROXY_URL" || fail 'the next run must continue'
grep -qx 'restart docker.service' "$log" || fail 'the missed restart must happen'
pass 'a restart that failed is done by the next run'

run_proxy off || fail 'off must succeed'
[ -z "$(find "$root/etc" -type f ! -path '*/sudoers.d/*' ! -path '*/dotfiles/*')" ] &&
  [ ! -d "$root/etc/systemd/system/docker.service.d" ] ||
  fail "off must leave nothing in /etc: $(find "$root/etc" -type f)"
if command -v zsh >/dev/null 2>&1; then
  [ "$(shell_sees)" = '||' ] || fail "off must clear a stale environment, got: $(shell_sees)"
  [ -z "$(alias_sees "$home")" ] || fail 'off must hold for the aliases too'
fi
pass 'off removes everything'

docker_default() { jq -r ".proxies.default.$1" "$docker_config"; }

run_proxy "$PROXY_URL" || fail 'a proxy must be set'
[ "$(docker_default httpProxy) $(docker_default httpsProxy)" = "$PROXY_URL $PROXY_URL" ] ||
  fail 'builds and containers must get the proxy'
case "$(docker_default noProxy)" in
  localhost,*,100.64.0.0/10,*) ;;
  *) fail 'builds and containers must reach private addresses directly' ;;
esac
[ -z "$(find "$docker_config" -perm -040)" ] || fail 'the file can hold logins, so it must be private'
run_proxy off || fail 'off must succeed'
[ ! -e "$docker_config" ] || fail 'off must remove a file that only held the proxy'

cat >"$docker_config" <<'JSON'
{
  "auths": {"registry.test": {"auth": "c2VjcmV0"}},
  "proxies": {
    "default": {"ftpProxy": "http://ftp.test:1", "noProxy": "mine.test"},
    "tcp://other.test": {"httpProxy": "http://other.test:1"}
  }
}
JSON
cp "$docker_config" "$test_tmp/docker-config-before"
run_proxy "$PROXY_URL" || fail 'an existing file must be completed'
case "$(docker_default noProxy)" in
  mine.test,localhost,*) ;;
  *) fail 'the direct hosts of others must stay' ;;
esac
jq '.auths["second.test"] = {} | .proxies.default.noProxy += ",later.test"' \
  "$docker_config" >"$test_tmp/docker-config" && cp "$test_tmp/docker-config" "$docker_config"
run_proxy --check "$PROXY_URL" || fail 'what others add is no difference'
run_proxy "$OTHER_PROXY_URL" || fail 'another proxy must replace the first'
[ "$(docker_default httpProxy)" = "$OTHER_PROXY_URL" ] || fail 'the proxy must be replaced'
run_proxy off || fail 'off must succeed'
[ "$(jq -S . "$docker_config")" = "$(jq -S '.auths["second.test"] = {} |
  .proxies.default.noProxy += ",later.test"' "$test_tmp/docker-config-before")" ] ||
  fail "off must take back only its own part: $(cat "$docker_config")"
pass 'docker builds and containers get the proxy, and off takes back only that'

jq '.proxies.default.httpProxy = "http://theirs.test:1"' "$test_tmp/docker-config-before" >"$docker_config"
cp "$docker_config" "$test_tmp/docker-config"
! run_proxy "$PROXY_URL" || fail 'a proxy written by someone else must stop the run'
grep -qF "$docker_config" "$output" || fail 'the file must be named'
run_proxy --check off || fail 'a stopped run must change nothing'
run_proxy http://127.0.0.1:3128 || fail 'a proxy on this machine must be accepted'
grep -q 'containers cannot reach' "$output" || fail 'the gap must be told'
run_proxy off || fail 'off must succeed'
cmp -s "$docker_config" "$test_tmp/docker-config" || fail 'the proxy of someone else must stay'
printf 'not json' >"$docker_config"
! run_proxy "$PROXY_URL" || fail 'a broken file must stop the run'
run_proxy http://127.0.0.1:3128 && fail 'a broken file must stop the run'
[ "$(cat "$docker_config")" = 'not json' ] || fail 'a broken file must stay'
rm "$docker_config"
run_proxy off || fail 'off must succeed'
pass 'a docker proxy that is not ours stays, and one containers cannot reach is not given to them'

# httpx, which many Python clients use, refuses to start over an IPv6 network.
! sh "$scripts/dotfiles-proxy-system" --print-direct-hosts | grep -q ':[^,]*/' ||
  fail 'an IPv6 network among the direct hosts breaks httpx'
pass 'the direct hosts hold nothing that breaks a common client'

mv "$test_tmp/orbctl" "$fake_bin/orbctl"
forget_orbstack
: >"$log"
TEST_OS=Darwin run_proxy "$PROXY_URL" || fail 'macOS must succeed'
grep -qx "orbctl network_proxy=$PROXY_URL" "$log" || fail 'OrbStack must get the proxy'
grep -q '^orbctl network.proxy.exclude=.*,100\.64\.0\.0/10,\.ts\.net,\*\.ts\.net$' "$log" ||
  fail 'OrbStack must reach the tailnet directly'
[ ! -e "$docker_config" ] || fail 'OrbStack gives containers the proxy itself'
grep -qx 'restart system/homebrew.mxcl.tailscale' "$log" || fail 'tailscaled must restart'
[ ! -e "$root/etc/apt/apt.conf.d/95dotfiles-proxy" ] || fail 'macOS has no apt'
: >"$log"
TEST_OS=Darwin run_proxy off || fail 'macOS off must succeed'
grep -qx 'orbctl network_proxy=auto' "$log" || fail 'OrbStack must return to its default'
[ ! -e "$root/etc/tailscale" ] || fail 'off must leave nothing for tailscaled'
grep -q ',\*\.ts\.net$' "$log.orb-network.proxy.exclude" || fail 'off must keep the direct hosts'

for value in "$PROXY_URL" off; do
  printf 'mine.test,.ts.net\n' >"$log.orb-network.proxy.exclude"
  ! TEST_OS=Darwin run_proxy --check "$value" || fail '--check must see missing direct hosts'
  TEST_OS=Darwin run_proxy "$value" || fail "$value must complete the list"
  grep -q '^mine\.test,\.ts\.net,localhost,.*,\*\.ts\.net$' "$log.orb-network.proxy.exclude" ||
    fail "the hosts of others must stay: $(cat "$log.orb-network.proxy.exclude")"
  printf '%s,later.test\n' "$(cat "$log.orb-network.proxy.exclude")" >"$log.orb-new"
  mv "$log.orb-new" "$log.orb-network.proxy.exclude"
  TEST_OS=Darwin run_proxy --check "$value" || fail 'a host someone added is no difference'
done
pass 'OrbStack keeps the direct hosts with a proxy and without, beside those of others'

printf 'mine.test\n' >"$log.orb-network.proxy.exclude"
before=$(find "$home" "$root" -type f -exec cksum {} + | sort)
! TEST_OS=Darwin run_proxy --check --direct-hosts || fail '--check must see missing direct hosts'
: >"$log"
TEST_OS=Darwin run_proxy --direct-hosts || fail '--direct-hosts must succeed'
TEST_OS=Darwin run_proxy --check --direct-hosts || fail 'the list must be complete'
[ "$(grep -vc '^orbctl network.proxy.exclude=mine.test,localhost,' "$log")" = 0 ] ||
  fail "only the list may change: $(cat "$log")"
[ "$(find "$home" "$root" -type f -exec cksum {} + | sort)" = "$before" ] ||
  fail '--direct-hosts must write no file'
mv "$fake_bin/orbctl" "$test_tmp/orbctl"
printf '#!/bin/sh\nexit 1\n' >"$fake_bin/orbctl"
chmod +x "$fake_bin/orbctl"
status=0
TEST_OS=Darwin run_proxy --check --direct-hosts || status=$?
[ "$status" -eq 2 ] || fail "OrbStack that does not answer is an error, got: $status"
rm "$fake_bin/orbctl"
TEST_OS=Darwin run_proxy --direct-hosts && TEST_OS=Darwin run_proxy --check --direct-hosts ||
  fail 'without OrbStack there is nothing to do'
pass '--direct-hosts only completes the list of OrbStack'

rm "$installed_program"
TEST_OS=Darwin run_proxy "$PROXY_URL" ||
  fail 'a Mac without the Homebrew Tailscale needs no root part'
grep -q 'OrbStack is not installed; skipped' "$output" || fail 'the skip must be told'
pass 'macOS covers OrbStack and the Homebrew Tailscale'

echo "1..$tests"
