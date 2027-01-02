#!/usr/bin/env bash

set -euo pipefail

repo_root=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
test_tmp=$(mktemp -d "${TMPDIR:-/tmp}/dotfiles-first-step-test.XXXXXX")
trap 'rm -rf -- "$test_tmp"' EXIT HUP INT TERM

fake_bin=$test_tmp/bin
served=$test_tmp/served
tests=0
TEST_KEY='ssh-ed25519 AAAATESTKEY tester@host'
TEST_PROXY=http://proxy.test:3128

fail() {
  printf 'not ok - %s\n' "$*" >&2
  [ ! -f "${output:-}" ] || sed 's/^/  | /' "$output" >&2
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

mkdir -p "$fake_bin" "$served/bin"
cp "$repo_root/bin/dotfiles-proxy" "$repo_root/bin/dotfiles-linux-packages" "$served/bin"
# It sets its own PATH on purpose, so that line is edited.
sed "s#^PATH=.*#PATH=$fake_bin:/usr/bin:/bin#" "$repo_root/bin/dotfiles-awake-on-power" \
  >"$served/bin/dotfiles-awake-on-power"
cp "$repo_root/Linuxfile" "$served"

# Every command that could reach the real machine is replaced. TEST_STATE holds
# what the fakes remember; TEST_ROOT stands for /.
write_fake uname <<'FAKE'
#!/bin/sh
case "$1" in
  -s) printf '%s\n' "$TEST_OS" ;;
  -m) printf '%s\n' "$TEST_ARCH" ;;
esac
FAKE
write_fake id <<'FAKE'
#!/bin/sh
case "$1" in
  -un) printf 'tester\n' ;;
  -u) printf '1000\n' ;;
  -nG) printf 'tester %s\n' "$(cat "$TEST_STATE/groups" 2>/dev/null)" ;;
esac
FAKE
write_fake sudo <<'FAKE'
#!/bin/sh
printf 'sudo %s\n' "$*" >>"$TEST_STATE/log"
case "$1" in
  -v) exit 0 ;;
  -n) shift ;;
  --) shift ;;
esac
[ "$1" != -v ] || exit 0
exec "$@"
FAKE
# The real owner of the test's directories is the tester, not root.
write_fake ls <<'FAKE'
#!/bin/sh
for path do :; done
printf '%s 0 0 Jan 1 00:00 %s\n' "$(cat "$TEST_STATE/listing" 2>/dev/null ||
  printf 'drwxr-xr-x 2 0')" "$path"
FAKE
write_fake visudo <<'FAKE'
#!/bin/sh
[ ! -e "$TEST_STATE/visudo-fails" ]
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
output_file=
for argument do
  [ "${previous:-}" != -o ] || output_file=$argument
  previous=$argument
  case "$argument" in
    http*://* | test://*) url=$argument ;;
  esac
done
printf 'curl %s proxy=%s\n' "$url" "${https_proxy:-}" >>"$TEST_STATE/log"
case "$url" in
  test://repo/*) cp "$TEST_SERVED/${url#test://repo/}" "$output_file" ;;
  https://github.com) [ ! -e "$TEST_STATE/proxy-is-dead" ] ;;
  */Homebrew/install/*) cp "$TEST_SERVED/homebrew.sh" "$output_file" ;;
  https://tailscale.com/*) cp "$TEST_SERVED/tailscale.sh" "$output_file" ;;
  *) exit 22 ;;
esac
FAKE
# Tailscale without a fixed name takes the host name, in lower case.
write_fake follow-host-name <<'FAKE'
#!/bin/sh
[ ! -e "$TEST_STATE/tailscale-daemon" ] || [ -e "$TEST_STATE/tailscale-hostname" ] ||
  printf '%s\n' "$1" | tr '[:upper:]' '[:lower:]' >"$TEST_STATE/tailscale-name"
FAKE
# Linux
write_fake apt-get <<'FAKE'
#!/bin/sh
[ ! -e "$TEST_STATE/apt-fails" ] || exit 100
printf 'apt-get %s\n' "$*" >>"$TEST_STATE/log"
case "$*" in
  *install*)
    for package do
      printf '%s\n' "$package"
      [ "$package" != jq ] || ln -s "$TEST_JQ" "$TEST_MACHINE_BIN/jq"
    done >>"$TEST_STATE/packages"
    ;;
esac
FAKE
write_fake dpkg-query <<'FAKE'
#!/bin/sh
for package do :; done
grep -qxF -- "$package" "$TEST_STATE/packages" 2>/dev/null &&
  printf 'install ok installed'
FAKE
write_fake locale <<'FAKE'
#!/bin/sh
cat "$TEST_STATE/locales" 2>/dev/null
FAKE
write_fake localedef <<'FAKE'
#!/bin/sh
grep -qx locales "$TEST_STATE/packages" || exit 1
printf 'en_US.utf8\n' >"$TEST_STATE/locales"
FAKE
write_fake hostnamectl <<'FAKE'
#!/bin/sh
case "$1" in
  --static) cat "$TEST_STATE/hostname" ;;
  set-hostname)
    printf '%s\n' "$2" >"$TEST_STATE/hostname"
    follow-host-name "$2"
    ;;
esac
FAKE
write_fake systemctl <<'FAKE'
#!/bin/sh
for unit do :; done
case "$1" in
  is-active) [ -e "$TEST_STATE/active-$unit" ] ;;
  enable) : >"$TEST_STATE/active-$unit" ;;
  stop) rm -f "$TEST_STATE/active-$unit" ;;
  restart)
    [ ! -e "$TEST_STATE/restart-fails" ] || exit 1
    printf 'restart %s\n' "$unit" >>"$TEST_STATE/log"
    ;;
esac
FAKE
write_fake loginctl <<'FAKE'
#!/bin/sh
mkdir -p "$TEST_ROOT/var/lib/systemd/linger"
: >"$TEST_ROOT/var/lib/systemd/linger/$2"
FAKE
write_fake getent <<'FAKE'
#!/bin/sh
printf 'tester:x:1000:1000::/home/tester:%s\n' "$(cat "$TEST_STATE/shell")"
FAKE
write_fake usermod <<'FAKE'
#!/bin/sh
case "$1" in
  -s) printf '%s\n' "$2" >"$TEST_STATE/shell" ;;
  -aG) printf '%s\n' "$2" >"$TEST_STATE/groups" ;;
esac
FAKE
# macOS
write_fake scutil <<'FAKE'
#!/bin/sh
case "$1" in
  --get) cat "$TEST_STATE/scutil-$2" 2>/dev/null ;;
  --set)
    printf '%s\n' "$3" >"$TEST_STATE/scutil-$2"
    follow-host-name "$3"
    ;;
  --proxy) cat "$TEST_STATE/system-proxy" 2>/dev/null || : ;;
esac
FAKE
write_fake launchctl <<'FAKE'
#!/bin/sh
case "$1" in
  print) [ -e "$TEST_STATE/loaded-${2#system/}" ] ;;
  bootstrap)
    [ ! -e "$TEST_STATE/launchctl-is-blocked" ] || exit 5
    case "$3" in
      */ssh.plist) : >"$TEST_STATE/loaded-com.openssh.sshd" ;;
      */dotfiles.awake-on-power.plist)
        [ -f "$3" ] && : >"$TEST_STATE/loaded-dotfiles.awake-on-power"
        ;;
      *) : >"$TEST_STATE/loaded-com.apple.screensharing" ;;
    esac
    ;;
  bootout) rm "$TEST_STATE/loaded-${2#system/}" ;;
  kickstart) printf 'restart %s\n' "$3" >>"$TEST_STATE/log" ;;
esac
FAKE
write_fake nc <<'FAKE'
#!/bin/sh
for port do :; done
case "$port" in
  22) [ -e "$TEST_STATE/loaded-com.openssh.sshd" ] ;;
  5900) [ -e "$TEST_STATE/loaded-com.apple.screensharing" ] ;;
esac
FAKE
write_fake dscl <<'FAKE'
#!/bin/sh
case "$3" in
  /Groups/*) [ -e "$TEST_STATE/group-${3#/Groups/}" ] ;;
  /Users/*) printf 'UserShell: %s\n' "$(cat "$TEST_STATE/shell")" ;;
esac
FAKE
write_fake dseditgroup <<'FAKE'
#!/bin/sh
for group do :; done
case "$2" in
  checkmember) grep -q tester "$TEST_STATE/group-$group" ;;
  edit) printf 'tester\n' >>"$TEST_STATE/group-$group" ;;
esac
FAKE
write_fake chsh <<'FAKE'
#!/bin/sh
printf '%s\n' "$2" >"$TEST_STATE/shell"
FAKE
write_fake networksetup <<'FAKE'
#!/bin/sh
case "$1" in
  -listallnetworkservices)
    printf 'An asterisk (*) denotes that a network service is disabled.\nWi-Fi\n*Old\nUSB LAN\n'
    ;;
  -get*) cat "$TEST_STATE/system-${1#-get} $2" ;;
  *)
    printf 'networksetup %s\n' "$*" >>"$TEST_STATE/log"
    kind=${1#-set}
    case "$kind" in
      *state)
        settings="$TEST_STATE/system-${kind%state} $2"
        [ "$3" = on ] && enabled=Yes || enabled=No
        { printf 'Enabled: %s\n' "$enabled"; sed 1d "$settings"; } >"$settings.new"
        mv "$settings.new" "$settings"
        ;;
      *)
        printf 'Enabled: Yes\nServer: %s\nPort: %s\nAuthenticated Proxy Enabled: 0\n' \
          "$3" "$4" >"$TEST_STATE/system-$kind $2"
        ;;
    esac
    ;;
esac
FAKE
write_fake xcode-select <<'FAKE'
#!/bin/sh
[ -e "$TEST_STATE/command-line-tools" ]
FAKE
write_fake arch <<'FAKE'
#!/bin/sh
[ "$*" = '-x86_64 /usr/bin/true' ] && [ -e "$TEST_STATE/rosetta" ]
FAKE
# The real one can report success without having installed anything.
write_fake softwareupdate <<'FAKE'
#!/bin/sh
[ "$*" = '--install-rosetta --agree-to-license' ] || exit 64
sed -n 's/^Server: /softwareupdate proxy=/p' "$TEST_STATE/system-securewebproxy Wi-Fi" >>"$TEST_STATE/log"
[ -e "$TEST_STATE/rosetta-fails" ] || : >"$TEST_STATE/rosetta"
FAKE
write_fake caffeinate </dev/null
# Without the battery file it is a desktop, whose only power source is AC.
write_fake pmset <<'FAKE'
#!/bin/sh
case "$*" in
  '-g batt')
    printf "Now drawing from '%s Power'\n" "$(cat "$TEST_STATE/power" 2>/dev/null || printf AC)"
    [ ! -e "$TEST_STATE/battery" ] ||
      printf ' -InternalBattery-0 (id=1)\t80%%; AC attached; not charging present: true\n'
    ;;
  '-g custom')
    printf 'Battery Power:\n displaysleep         2\n sleep                1\n'
    printf 'AC Power:\n displaysleep         10\n sleep                %s\n' \
      "$(cat "$TEST_STATE/ac-sleep" 2>/dev/null || printf 1)"
    ;;
  '-g pslog') printf "pmset is in logging mode now.\nNow drawing from 'some Power'\n" ;;
  '-a disablesleep '[01])
    # The kernel hears of it from powerd, which takes as long as the test says.
    printf '%s' "$3" >"$TEST_STATE/asked-of-powerd"
    [ "$(cat "$TEST_STATE/powerd-delay")" != 0 ] || mv "$TEST_STATE/asked-of-powerd" "$TEST_STATE/sleep-disabled"
    printf 'pmset %s\n' "$*" >>"$TEST_STATE/log"
    ;;
  sleepnow)
    printf 'pmset sleepnow\n' >>"$TEST_STATE/log"
    refusals=$(cat "$TEST_STATE/sleep-refusals")
    if [ "$(cat "$TEST_STATE/sleep-disabled")" = 1 ] || [ "$refusals" != 0 ]; then
      printf '%s' "$((refusals - 1))" >"$TEST_STATE/sleep-refusals"
      exit 0
    fi
    printf 'asleep once\n' >"$TEST_STATE/last-sleep"
    ;;
  '-c sleep 0') printf '0' >"$TEST_STATE/ac-sleep" ;;
  *) exit 64 ;;
esac
FAKE
write_fake ioreg <<'FAKE'
#!/bin/sh
[ "$*" = '-r -c IOPMrootDomain -d 1' ] || exit 64
case "$(cat "$TEST_STATE/sleep-disabled")" in 1) disabled=Yes ;; *) disabled=No ;; esac
printf '      "AppleClamshellCausesSleep" = No\n      "AppleClamshellState" = %s\n      "SleepDisabled" = %s\n' \
  "$(cat "$TEST_STATE/lid-is-closed")" "$disabled"
FAKE
write_fake sysctl <<'FAKE'
#!/bin/sh
[ "$*" = '-n kern.sleeptime' ] || exit 64
cat "$TEST_STATE/last-sleep"
FAKE
# A second passes: powerd gets to what it was asked, and someone may touch the Mac.
write_fake sleep <<'FAKE'
#!/bin/sh
[ -e "$TEST_STATE/powerd-delay" ] || exec /bin/sleep "$@"
delay=$(($(cat "$TEST_STATE/powerd-delay") - $1))
printf '%s' "$delay" >"$TEST_STATE/powerd-delay"
if [ "$delay" -le 0 ] && [ -e "$TEST_STATE/asked-of-powerd" ]; then
  mv "$TEST_STATE/asked-of-powerd" "$TEST_STATE/sleep-disabled"
fi
[ ! -e "$TEST_STATE/meanwhile" ] || . "$TEST_STATE/meanwhile"
FAKE
write_fake open <<'FAKE'
#!/bin/sh
printf 'open %s\n' "$*" >>"$TEST_STATE/log"
: >"$TEST_STATE/tailscale-daemon"
FAKE

# Installed by their installers below, so absent from a new computer.
cat >"$served/tailscale-fake" <<'FAKE'
#!/bin/sh
printf 'tailscale %s\n' "$*" >>"$TEST_STATE/log"
[ -e "$TEST_STATE/tailscale-daemon" ] || exit 1
for argument do
  case "$argument" in
    --hostname=*)
      [ -e "$TEST_STATE/tailscale-forgets" ] || printf '%s\n' "${argument#--hostname=}" >"$TEST_STATE/tailscale-hostname"
      ;;
  esac
done
case "$1" in
  status)
    printf '{\n  "BackendState": "%s",\n  "Self": {\n    "DNSName": "%s.tail.ts.net."\n  }\n}\n' \
      "$(cat "$TEST_STATE/tailscale-state")" \
      "$(cat "$TEST_STATE/tailscale-hostname" 2>/dev/null || cat "$TEST_STATE/tailscale-name")"
    ;;
  up)
    printf 'To authenticate, visit: https://login.test\n'
    printf 'Running\n' >"$TEST_STATE/tailscale-state"
    ;;
  debug)
    printf '  "OperatorUser": "%s",\n  "Hostname": "%s",\n' \
      "$(cat "$TEST_STATE/operator" 2>/dev/null)" "$(cat "$TEST_STATE/tailscale-hostname" 2>/dev/null)"
    ;;
esac
case "$*" in
  *--operator=*) printf 'tester\n' >"$TEST_STATE/operator" ;;
esac
FAKE
cat >"$served/tailscale.sh" <<'FAKE'
#!/bin/sh
printf 'tailscale installer proxy=%s\n' "${https_proxy:-}" >>"$TEST_STATE/log"
cp "$TEST_SERVED/tailscale-fake" "$TEST_MACHINE_BIN/tailscale"
chmod +x "$TEST_MACHINE_BIN/tailscale"
: >"$TEST_STATE/tailscale-daemon"
FAKE
cat >"$served/homebrew.sh" <<'FAKE'
#!/bin/bash
[ "$NONINTERACTIVE" = 1 ] || exit 1
printf 'homebrew installer\n' >>"$TEST_STATE/log"
[ ! -e "$TEST_STATE/homebrew-fails" ] || exit 1
[ ! -e "$TEST_STATE/homebrew-is-killed" ] || { kill -9 "$PPID"; exit 1; }
: >"$TEST_STATE/command-line-tools"
cp "$TEST_SERVED/brew-fake" "$TEST_MACHINE_BIN/brew"
chmod +x "$TEST_MACHINE_BIN/brew"
FAKE
cat >"$served/brew-fake" <<'FAKE'
#!/bin/sh
printf 'brew %s no_sudo=%s\n' "$*" "${HOMEBREW_NO_SUDO:-}" >>"$TEST_STATE/log"
case "$1" in
  install)
    cp "$TEST_SERVED/tailscale-fake" "$TEST_MACHINE_BIN/tailscale"
    chmod +x "$TEST_MACHINE_BIN/tailscale"
    ;;
  services) : >"$TEST_STATE/tailscale-daemon" ;;
esac
FAKE

new_machine() {
  machine=$test_tmp/machine-$1
  TEST_OS=$2
  TEST_ARCH=$3
  TEST_STATE=$machine/state
  TEST_ROOT=$machine/root
  TEST_MACHINE_BIN=$machine/bin
  home=$machine/home
  log=$TEST_STATE/log
  output=$machine/output
  done_file=$home/.local/state/dotfiles/first-step-done
  mkdir -p "$TEST_STATE" "$TEST_ROOT/etc/default" "$TEST_MACHINE_BIN" "$home"
  printf '127.0.0.1\tlocalhost\n127.0.1.1\told-name\n' >"$TEST_ROOT/etc/hosts"
  printf 'old-name\n' >"$TEST_STATE/hostname"
  printf 'NeedsLogin\n' >"$TEST_STATE/tailscale-state"
  printf 'old-name\n' >"$TEST_STATE/tailscale-name"
  printf '/bin/bash\n' >"$TEST_STATE/shell"
  : >"$log"
  for service in Wi-Fi Old 'USB LAN'; do
    for kind in webproxy securewebproxy; do
      printf 'Enabled: No\nServer: \nPort: 0\nAuthenticated Proxy Enabled: 0\n' \
        >"$TEST_STATE/system-$kind $service"
    done
  done
  [ "$TEST_OS" != Linux ] || mkdir -p "$TEST_ROOT/etc/apt/apt.conf.d"
  [ "$TEST_OS" != Darwin ] || mkdir -p "$TEST_ROOT/Library/LaunchDaemons"
  # The root part ignores the environment on purpose, so its paths are edited.
  sed -e "s#^SYSTEM_ROOT=.*#SYSTEM_ROOT=$TEST_ROOT#" \
    -e "s#^PATH=.*#PATH=$fake_bin:/usr/bin:/bin#" \
    "$repo_root/bin/dotfiles-proxy-system" >"$served/bin/dotfiles-proxy-system"
}

run_first_step() {
  env -i \
    HOME="$home" TMPDIR="$test_tmp" \
    PATH="$fake_bin:$TEST_MACHINE_BIN:$test_tmp/tools" \
    TEST_OS="$TEST_OS" TEST_ARCH="$TEST_ARCH" TEST_STATE="$TEST_STATE" \
    TEST_ROOT="$TEST_ROOT" TEST_MACHINE_BIN="$TEST_MACHINE_BIN" \
    TEST_SERVED="$served" TEST_JQ="$jq_path" DOTFILES_SYSTEM_ROOT="$TEST_ROOT" \
    DOTFILES_RAW_URL=test://repo \
    "${TEST_SHELL:-/bin/sh}" "$repo_root/bin/dotfiles-first-step" \
    --name newbox --user tester --authorized-key "$TEST_KEY" "$@" \
    >"$output" 2>&1 </dev/null
}

# The real docker, brew, and tailscale must stay out of reach, so the tests get
# only the plain tools.
mkdir -p "$test_tmp/tools"
jq_path=$(command -v jq)
for tool in awk bash cat chmod cksum cmp cp cut dirname env find grep head ln \
  mkdir mktemp mv readlink rm rmdir sed sh sleep sort tail touch tr wget; do
  tool_path=$(command -v "$tool" || true)
  [ -z "$tool_path" ] || ln -s "$tool_path" "$test_tmp/tools/$tool"
done
printf '#!/bin/sh\n' >"$test_tmp/tools/zsh"
chmod +x "$test_tmp/tools/zsh"

snapshot() {
  find "$home" "$TEST_ROOT" -type f -exec cksum {} + | sort
  find "$home" "$TEST_ROOT" -type l | sort
}

expect_second_run_to_change_nothing() {
  snapshot >"$machine/before"
  touch "$machine/reference"
  : >"$log"
  run_first_step "$@" || fail 'the second run must succeed'
  snapshot >"$machine/after"
  cmp -s "$machine/before" "$machine/after" || fail 'the second run changed files'
  ! grep -q '^    ' "$output" || fail 'the second run reported a change'
  ! grep '^sudo ' "$log" | grep -qvx 'sudo \(-v\|-n -v\)' ||
    fail "the second run used sudo: $(grep '^sudo ' "$log")"
  [ -f "$done_file" ] && [ ! "$done_file" -nt "$machine/reference" ] ||
    fail 'the second run must leave the done file alone'
}

# --- Refusals ---

new_machine intel Darwin x86_64
! run_first_step || fail 'an Intel Mac must be refused'
grep -q 'Intel Macs are not supported' "$output" || fail 'the refusal needs a reason'
[ ! -s "$log" ] || fail 'a refused computer must not be touched'
new_machine arm Linux aarch64
! run_first_step || fail 'ARM Linux must be refused'
[ ! -s "$log" ] || fail 'a refused computer must not be touched'
new_machine user Linux x86_64
! run_first_step --user somebody || fail 'another user name must be refused'
grep -q 'must be "somebody"' "$output" || fail 'the refusal needs a reason'
[ ! -s "$log" ] || fail 'a refused computer must not be touched'
pass 'a wrong processor or user name is refused before anything happens'

new_machine arguments Linux x86_64
for bad_arguments in '--name -x' '--name Upper' '--name a.b' '--computer-name a.b' \
  '--computer-name Box-' '--protect-process a|b' \
  '--authorized-key nonsense' '--unknown x'; do
  # shellcheck disable=SC2086 # Two words on purpose.
  ! run_first_step $bad_arguments || fail "must refuse: $bad_arguments"
done
! run_first_step --proxy 'http://proxy.test:3128/$(x)' || fail 'a bad proxy must be refused'
! grep -q '^sudo' "$log" || fail 'bad arguments must be refused before sudo'
pass 'bad arguments are refused before sudo'

# --- macOS ---

new_machine mac Darwin arm64
: >"$TEST_STATE/group-com.apple.access_ssh"
: >"$TEST_STATE/battery"
run_first_step --proxy "$TEST_PROXY" --screen-sharing --awake-on-power --rosetta \
  --protect-process extra || fail 'a new Mac must succeed'
for name_kind in ComputerName HostName LocalHostName; do
  [ "$(cat "$TEST_STATE/scutil-$name_kind")" = newbox ] || fail "$name_kind is not set"
done
grep -q tester "$TEST_STATE/group-com.apple.access_ssh" ||
  fail 'the user must be let into a restricted ssh group'
[ "$(cat "$home/.ssh/authorized_keys")" = "$TEST_KEY" ] || fail 'the key is missing'
[ -z "$(find "$home/.ssh" -perm -040)" ] || fail 'the key file must be private'
grep -qx 'brew install --formula tailscale no_sudo=1' "$log" ||
  fail 'brew must not drop the sudo password'
grep -q '^sudo .*brew services start tailscale' "$log" || fail 'the daemon needs root'
grep -q 'https://login.test' "$output" || fail 'the sign-in link must be shown'
grep -q 'turn it off, then on' "$output" || fail 'the remaining click must be explained'
grep -qx "HTTPS_PROXY=$TEST_PROXY" "$TEST_ROOT/etc/tailscale/tailscaled-env.txt" ||
  fail 'tailscaled must get the proxy'
grep -qx 'networksetup -setsecurewebproxy USB LAN proxy.test 3128' "$log" ||
  fail 'the Command Line Tools need the system proxy'
! grep -q 'networksetup.*Old' "$log" || fail 'a disabled network service must be skipped'
! grep -l 'Enabled: Yes' "$TEST_STATE"/system-*proxy* || fail 'the system proxy must be taken back'
[ "$(cat "$TEST_STATE/shell")" = /bin/zsh ] || fail 'the login shell must be zsh'
awake_plist=$TEST_ROOT/Library/LaunchDaemons/dotfiles.awake-on-power.plist
grep -qx "sudo launchctl bootstrap system $awake_plist" "$log" || fail 'the daemon must be started'
grep -qx 'sudo pmset -c sleep 0' "$log" || fail 'it must not sleep when idle on AC'
[ -f "$done_file" ] || fail 'the done file is missing'
grep -qx 'sudo softwareupdate --install-rosetta --agree-to-license' "$log" ||
  fail 'Rosetta must be installed without a question'
grep -qx 'softwareupdate proxy=proxy.test' "$log" || fail 'softwareupdate needs the system proxy'
expect_second_run_to_change_nothing --proxy "$TEST_PROXY" --screen-sharing --awake-on-power --rosetta
pass 'a new Mac is prepared, and a second run changes nothing'

new_machine sleeping-macbook Darwin arm64
: >"$TEST_STATE/battery"
run_first_step || fail 'a MacBook must succeed'
! grep -Eq 'sudo pmset|awake-on-power.plist' "$log" ||
  fail 'without --awake-on-power a MacBook must sleep as before'
new_machine desktop-mac Darwin arm64
run_first_step --awake-on-power || fail 'a desktop Mac must succeed'
! grep -Eq 'sudo pmset|awake-on-power.plist' "$log" ||
  fail '--awake-on-power is only for a Mac with a battery'
pass 'only a MacBook that is told to stay awake has its sleep changed'

! grep -q softwareupdate "$log" || fail 'without --rosetta its license must not be accepted'
: >"$TEST_STATE/rosetta-fails"
! run_first_step --rosetta || fail 'a missing Rosetta must stop the run'
grep -q 'Stopped at "Rosetta"' "$output" || fail 'the failed step must be named'
rm "$TEST_STATE/rosetta-fails"
run_first_step --rosetta || fail 'the next run must continue'
pass 'Rosetta is installed only on request, and looked for afterwards'

new_machine updated-macbook Darwin arm64
: >"$TEST_STATE/battery"
run_first_step --awake-on-power || fail 'a MacBook must succeed'
awake_plist=$TEST_ROOT/Library/LaunchDaemons/dotfiles.awake-on-power.plist
cp "$awake_plist" "$machine/current.plist"
printf 'an older program\n' >"$awake_plist"
: >"$log"
run_first_step --awake-on-power || fail 'an update must succeed'
cmp -s "$machine/current.plist" "$awake_plist" || fail 'the program must be replaced'
[ "$(grep -o 'launchctl boot[a-z]*' "$log" | tr '\n' ' ')" = \
  'launchctl bootout launchctl bootstrap ' ] || fail 'the old daemon must end before the new one starts'
rm "$TEST_STATE/loaded-dotfiles.awake-on-power"
run_first_step --awake-on-power || fail 'a stopped daemon must be started again'
[ -e "$TEST_STATE/loaded-dotfiles.awake-on-power" ] || fail 'the daemon must run'
expect_second_run_to_change_nothing --awake-on-power
pass 'a changed or stopped daemon is replaced and started'

# Runs the program as launchd reads it from the plist.
awake_program=$(sed -e '1,/<string>-c</d' -e '/^<\/string>/,$d' "$awake_plist" |
  sed -e 1d -e 's/&lt;/</g' -e 's/&gt;/>/g' -e 's/&amp;/\&/g')
# A test may set these for the next change of power.
powerd_delay=0
sleep_refusals=0
meanwhile=
expect_power_change() {
  printf '%s' "$1" >"$TEST_STATE/power"
  printf '%s' "$2" >"$TEST_STATE/sleep-disabled"
  printf '%s' "$3" >"$TEST_STATE/lid-is-closed"
  printf '%s' "$powerd_delay" >"$TEST_STATE/powerd-delay"
  printf '%s' "$sleep_refusals" >"$TEST_STATE/sleep-refusals"
  printf '%s' "$meanwhile" >"$TEST_STATE/meanwhile"
  printf 'never\n' >"$TEST_STATE/last-sleep"
  rm -f "$TEST_STATE/asked-of-powerd"
  : >"$log"
  TEST_STATE="$TEST_STATE" /bin/sh -c "$awake_program" || fail 'the daemon failed'
  [ "$(tr '\n' ';' <"$log")" = "$4" ] ||
    fail "on $1, disablesleep $2, lid closed $3: $(cat "$log")"
  powerd_delay=0 sleep_refusals=0 meanwhile=
}
expect_power_change AC 0 Yes 'pmset -a disablesleep 1;'
expect_power_change AC 1 Yes ''
expect_power_change Battery 1 No 'pmset -a disablesleep 0;'
expect_power_change Battery 1 Yes 'pmset -a disablesleep 0;pmset sleepnow;'
expect_power_change Battery 0 Yes ''
pass 'a MacBook stays awake on the adapter, and sleeps when unplugged with its lid closed'

powerd_delay=3
expect_power_change Battery 1 Yes 'pmset -a disablesleep 0;pmset sleepnow;'
[ "$(cat "$TEST_STATE/last-sleep")" = 'asleep once' ] || fail 'it must ask once the kernel allows sleep, not before'
powerd_delay=3 meanwhile='printf No >"$TEST_STATE/lid-is-closed"'
expect_power_change Battery 1 Yes 'pmset -a disablesleep 0;'
powerd_delay=3 meanwhile='printf AC >"$TEST_STATE/power"'
expect_power_change Battery 1 Yes 'pmset -a disablesleep 0;'
sleep_refusals=1
expect_power_change Battery 1 Yes 'pmset -a disablesleep 0;pmset sleepnow;pmset sleepnow;'
sleep_refusals=1 meanwhile='printf No >"$TEST_STATE/lid-is-closed"'
expect_power_change Battery 1 Yes 'pmset -a disablesleep 0;pmset sleepnow;'
sleep_refusals=99
expect_power_change Battery 1 Yes 'pmset -a disablesleep 0;pmset sleepnow;pmset sleepnow;pmset sleepnow;'
pass 'an unplugged MacBook is put to sleep when the kernel allows it, tried again, and left alone once in use'

new_machine used-mac Darwin arm64
mkdir -p "$TEST_ROOT/Applications/Tailscale.app/Contents/MacOS" "$home/.ssh"
cp "$served/tailscale-fake" "$TEST_ROOT/Applications/Tailscale.app/Contents/MacOS/Tailscale"
chmod +x "$TEST_ROOT/Applications/Tailscale.app/Contents/MacOS/Tailscale"
cp "$served/brew-fake" "$TEST_MACHINE_BIN/brew"
chmod +x "$TEST_MACHINE_BIN/brew"
: >"$TEST_STATE/command-line-tools"
: >"$TEST_STATE/tailscale-daemon"
printf 'Running\n' >"$TEST_STATE/tailscale-state"
printf 'newbox\n' >"$TEST_STATE/tailscale-hostname"
printf '/bin/zsh\n' >"$TEST_STATE/shell"
printf 'ssh-rsa AAAAOLD old@host' >"$home/.ssh/authorized_keys"
printf 'export MINE=1\n' >"$home/.zshenv"
run_first_step || fail 'a used Mac must succeed'
[ "$(cat "$home/.ssh/authorized_keys")" = "ssh-rsa AAAAOLD old@host
$TEST_KEY" ] || fail 'existing keys must stay, on their own lines'
[ "$(cat "$home/.zshenv")" = 'export MINE=1' ] || fail 'shell files must stay'
[ ! -e "$home/.config/dotfiles/proxy.sh" ] || fail 'without --proxy the proxy must stay'
! grep -Eq '^(brew|homebrew)|tailscale (up|set)' "$log" ||
  fail 'the existing Homebrew and Tailscale must be used as they are'
expect_second_run_to_change_nothing
pass 'a used Mac keeps its files, its Homebrew, and its Tailscale app'

! run_first_step --proxy "$TEST_PROXY" || fail 'a foreign ~/.zshenv must stop --proxy'
grep -q 'does not load' "$output" || fail 'the conflict must be explained'
[ "$(cat "$home/.zshenv")" = 'export MINE=1' ] || fail 'shell files must stay'
[ ! -e "$done_file" ] || fail 'a stopped run must not look done'
pass 'a conflicting ~/.zshenv stops the run and stays'

rm "$TEST_STATE/tailscale-hostname"
printf 'elsewhere\n' >"$TEST_STATE/tailscale-name"
run_first_step || fail 'a wrong tailnet name must be corrected'
grep -qx 'tailscale set --hostname=newbox' "$log" || fail 'the name must be asked for'
! grep -q 'sudo .*Tailscale.app' "$log" || fail 'the app must not run as root'
pass 'the Tailscale app is asked for the right name without root'

# As an earlier version left it: every name is the same, and none is fixed.
rm "$TEST_STATE/tailscale-hostname"
printf 'newbox\n' >"$TEST_STATE/tailscale-name"
: >"$log"
run_first_step --computer-name Testers-NewBox || fail 'a new computer name must succeed'
for name_kind in ComputerName HostName LocalHostName; do
  [ "$(cat "$TEST_STATE/scutil-$name_kind")" = Testers-NewBox ] || fail "$name_kind is not set"
done
[ "$(cat "$TEST_STATE/tailscale-hostname")" = newbox ] || fail 'the tailnet name must be fixed'
[ "$(cat "$TEST_STATE/tailscale-name")" = newbox ] ||
  fail 'the tailnet name must be fixed before the host name changes'
expect_second_run_to_change_nothing --computer-name Testers-NewBox
pass 'a computer name of its own leaves the tailnet name alone'

rm "$TEST_STATE/tailscale-hostname"
: >"$TEST_STATE/tailscale-forgets"
! run_first_step --computer-name Other-Name || fail 'a name that is not kept must stop the run'
grep -q 'did not keep the name' "$output" || fail 'the refusal needs a reason'
[ "$(cat "$TEST_STATE/scutil-HostName")" = Testers-NewBox ] ||
  fail 'the host name must wait for the tailnet name'
pass 'the host name stays while the tailnet name is not fixed'

new_machine blocked-mac Darwin arm64
: >"$TEST_STATE/launchctl-is-blocked"
! run_first_step || fail 'ssh that does not answer must stop the run'
grep -q 'turn on Remote Login in System Settings' "$output" || fail 'the click must be named'
grep -q 'Stopped at "ssh"' "$output" || fail 'the failed step must be named'
rm "$TEST_STATE/launchctl-is-blocked"
: >"$TEST_STATE/homebrew-fails"
! run_first_step --proxy "$TEST_PROXY" || fail 'a failed Homebrew must stop the run'
grep -q 'Stopped at "Homebrew"' "$output" || fail 'the failed step must be named'
grep -q '^networksetup -setwebproxy Wi-Fi proxy.test' "$log" || fail 'the system proxy must be set'
! grep -l 'Enabled: Yes' "$TEST_STATE"/system-*proxy* ||
  fail 'a failure must take the system proxy back'
[ ! -e "$done_file" ] || fail 'a stopped run must not look done'
rm "$TEST_STATE/homebrew-fails"
run_first_step --proxy "$TEST_PROXY" || fail 'the next run must continue'
[ -f "$done_file" ] || fail 'the done file is missing'
pass 'a failed step is named, and the next run continues there'

new_machine proxied-mac Darwin arm64
set_system_proxy() {
  printf 'Enabled: %s\nServer: %s\nPort: %s\nAuthenticated Proxy Enabled: %s\n' \
    "$2" "$3" "$4" "$5" >"$TEST_STATE/system-$1"
}
set_system_proxy 'webproxy Wi-Fi' Yes only-http.test 8080 0
set_system_proxy 'securewebproxy Wi-Fi' No filled-in.test 8443 0
set_system_proxy 'webproxy USB LAN' No with-password.test 8081 1
: >"$TEST_STATE/homebrew-is-killed"
# The braces hide the shell's own notice of the kill.
{ ! run_first_step --proxy "$TEST_PROXY"; } 2>/dev/null || fail 'a killed run must not succeed'
grep -q 'Server: proxy.test' "$TEST_STATE/system-securewebproxy Wi-Fi" ||
  fail 'the run must have been killed while the system proxy was changed'
grep -q 'with-password.test' "$TEST_STATE/system-webproxy USB LAN" ||
  fail 'a proxy whose password cannot be read must not be replaced'
rm "$TEST_STATE/homebrew-is-killed"
: >"$TEST_STATE/homebrew-fails"
! run_first_step --proxy "$TEST_PROXY" || fail 'a failed Homebrew must stop the run'
rm "$TEST_STATE/homebrew-fails"
run_first_step --proxy "$TEST_PROXY" || fail 'the next run must continue'
for settings in 'webproxy Wi-Fi|Yes only-http.test 8080 0' \
  'securewebproxy Wi-Fi|No filled-in.test 8443 0' \
  'webproxy USB LAN|No with-password.test 8081 1'; do
  [ "$(sed 's/.*: //' "$TEST_STATE/system-${settings%%|*}" | tr '\n' ' ')" = "${settings#*|} " ] ||
    fail "not restored: ${settings%%|*}: $(cat "$TEST_STATE/system-${settings%%|*}")"
done
grep -q 'Enabled: No' "$TEST_STATE/system-securewebproxy USB LAN" ||
  fail 'a proxy that was off must be off again'
expect_second_run_to_change_nothing --proxy "$TEST_PROXY"
pass 'the system proxy is as it was, also after a killed run'

# --- Linux ---

new_machine linux Linux x86_64
run_first_step --proxy "$TEST_PROXY" --screen-sharing --awake-on-power --rosetta \
  --computer-name Testers-NewBox --protect-process extra-name ||
  fail 'a new Linux computer must succeed'
[ "$(cat "$TEST_STATE/hostname")" = Testers-NewBox ] || fail 'the host name is not set'
[ "$(cat "$TEST_STATE/tailscale-name")" = old-name ] ||
  fail 'the tailnet name must be fixed before the host name changes'
grep -q '^127.0.1.1.*Testers-NewBox.*old-name' "$TEST_ROOT/etc/hosts" ||
  fail 'the new name must resolve and the old one stay'
for package in openssh-server earlyoom docker.io docker-buildx zsh git-lfs; do
  grep -qxF "$package" "$TEST_STATE/packages" || fail "missing package: $package"
done
[ -s "$TEST_STATE/locales" ] || fail 'the locale is missing'
[ "$(readlink "$TEST_ROOT/Users/tester")" = "$home" ] || fail '/Users link is missing'
grep -q "tailscaled|Xorg|extra-name)\$'\"\$" "$TEST_ROOT/etc/default/earlyoom" ||
  fail 'earlyoom must protect the extra process'
[ "$(cat "$TEST_STATE/groups")" = docker ] || fail 'the docker group is missing'
[ -e "$TEST_ROOT/var/lib/systemd/linger/tester" ] || fail 'linger is not enabled'
case "$(cat "$TEST_STATE/shell")" in
  */zsh) ;;
  *) fail 'the login shell must be zsh' ;;
esac
[ "$(jq -r .proxies.default.httpProxy "$home/.docker/config.json")" = "$TEST_PROXY" ] ||
  fail 'docker builds need the proxy, once jq is installed'
grep -qx "tailscale installer proxy=$TEST_PROXY" "$log" ||
  fail 'the installer must get the proxy through sudo'
grep -qx 'tailscale up --hostname=newbox --operator=tester' "$log" || fail 'the user must be the operator'
! grep -q 'Screen Sharing' "$output" || fail '--screen-sharing is for macOS only'
! grep -q pmset "$log" || fail '--awake-on-power is for macOS only'
! grep -q softwareupdate "$log" || fail '--rosetta is for macOS only'
expect_second_run_to_change_nothing --proxy "$TEST_PROXY" --computer-name Testers-NewBox \
  --protect-process extra-name
pass 'a new Linux computer is prepared, and a second run changes nothing'

new_machine unsafe-linux Linux x86_64
printf 'drwxr-xr-x 2 1000' >"$TEST_STATE/listing"
! run_first_step || fail 'a directory the user owns must stop the run'
grep -q 'Stopped at "Proxy"' "$output" || fail 'the failed step must be named'
[ -z "$(find "$TEST_ROOT/etc" -name 'dotfiles-proxy*')" ] || fail 'nothing may be installed'
pass 'a root part that others could replace is not installed'

new_machine broken-linux Linux x86_64
: >"$TEST_STATE/apt-fails"
! run_first_step || fail 'a failed package install must stop the run'
grep -q 'Stopped at "ssh"' "$output" || fail 'the failed step must be named'
rm "$TEST_STATE/apt-fails"
mkdir -p "$TEST_ROOT/Users/tester"
! run_first_step || fail 'a real /Users directory must stop the run'
grep -q 'is not a link to' "$output" || fail 'the conflict must be explained'
rmdir "$TEST_ROOT/Users/tester"
run_first_step || fail 'the next run must continue'
[ -f "$done_file" ] || fail 'the done file is missing'
pass 'Linux names the failed step and continues on the next run'

echo "1..$tests"
