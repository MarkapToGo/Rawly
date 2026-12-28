#!/bin/zsh
# Reinstalls the app on my devices before the free signing expires after 7 days.
# Started every 30 minutes by a LaunchAgent. Cheapest checks first, exits as early as possible.
#
#   renew.sh            automatic run
#   renew.sh --now      renew now, even when it is not due
#   renew.sh --status   show dates and the last log lines
#   renew.sh --setup    save the identifiers of the paired iPhone and iPad
#   renew.sh --build    build and sign only, install nothing
#   renew.sh --publish  hand the commit tagged stable to the automatic run
#
# macOS keeps background jobs away from external drives. So the LaunchAgent uses a copy of this script and a
# checkout of the stable commit in the folder below. Every run by hand from the project updates both.
setopt no_unset null_glob
zmodload zsh/datetime

here=${0:A:h}; repo=${here:h}; [[ ${here:t} == scripts && -e $repo/.git ]] || repo=""
home=${RAWLY_RENEW_HOME:-$HOME/Library/Application Support/app.rawly.renew}
renew_before=$((4 * 86400)); warn_before=$((2 * 86400))
mode=${1:-auto}

# --- 1. No network, no other programs: only small files are read. ---
typeset -A state
read_state() {
  state=(expires 0 stable "" failures 0 next_try 0 notified 0)
  local key value
  [[ -r $home/state-$1 ]] && while IFS='=' read -r key value; do [[ -n $key ]] && state[$key]=$value; done < $home/state-$1
}
typeset -A ids
if [[ -r $home/config ]]; then
  while IFS='=' read -r key value; do
    [[ $key == (iphone|ipad) && -n $value ]] && ids[$key]=$value
    [[ $key == xcode && -d $value ]] && export DEVELOPER_DIR=${DEVELOPER_DIR:-$value}
  done < $home/config
fi
stable=""; [[ -r $home/stable ]] && stable=$(<$home/stable)

due=()
for device in ${(ko)ids}; do
  read_state $device
  if [[ $mode == --now ]]; then due+=$device; continue; fi
  (( EPOCHSECONDS < state[next_try] )) && continue
  if (( state[expires] - EPOCHSECONDS <= renew_before )) || [[ $state[stable] != $stable ]]; then due+=$device; fi
done
[[ $mode == auto && ( ${#due} == 0 || -z $stable ) ]] && exit 0

# --- Helpers ---
mkdir -p $home
log() {
  print -r -- "$(strftime '%F %T' $EPOCHSECONDS) $*" >> $home/renew.log
  [[ $mode == auto ]] || print -r -- "$*"
  local lines=("${(@f)$(<$home/renew.log)}")
  (( ${#lines} > 300 )) && print -rl -- "${(@)lines[-200,-1]}" > $home/renew.log
  return 0
}
write_state() {
  local key
  for key in ${(ko)state}; do print -r -- "$key=$state[$key]"; done > $home/state-$1.new && mv $home/state-$1.new $home/state-$1
}
notify() { # At most once a day.
  (( EPOCHSECONDS - state[notified] < 86400 )) && return
  state[notified]=$EPOCHSECONDS
  osascript -e 'on run a' -e 'display notification (item 1 of a) with title "Rawly"' -e 'end run' "$1" >/dev/null 2>&1
}
date_text() { (( $1 > 0 )) && strftime '%F %H:%M' $1 || print -- unknown }
elapsed() { printf '%.2f s' $(( EPOCHREALTIME - $1 )) }

if [[ $mode == --status ]]; then
  print "stable: ${stable:-no tag yet}"
  (( ${#ids} )) || print "No device is set up. Connect it and run: scripts/renew.sh --setup"
  for device in ${(ko)ids}; do
    read_state $device
    print "$device: expires $(date_text $state[expires]), $(( state[expires] > EPOCHSECONDS ? (state[expires] - EPOCHSECONDS) / 86400 : 0 )) days left, version ${${state[stable]:-none}[1,8]}, failures $state[failures]"
  done
  launchctl print gui/$UID/app.rawly.renew >/dev/null 2>&1 && print "LaunchAgent: installed" || print "LaunchAgent: not installed"
  [[ -r $home/renew.log ]] && tail -5 $home/renew.log
  exit 0
fi

# --- Only one run at a time ---
if ! mkdir $home/lock 2>/dev/null; then
  owner=$(<$home/lock/pid) 2>/dev/null
  [[ -n $owner ]] && kill -0 $owner 2>/dev/null && { log "Another run is active."; exit 0 }
  rm -f $home/lock/pid; rmdir $home/lock 2>/dev/null; mkdir $home/lock || exit 1
fi
print $$ > $home/lock/pid
trap 'rm -f $home/lock/pid; rmdir $home/lock 2>/dev/null' EXIT
trap 'exit 1' INT TERM

source $here/xcode.sh || exit 1

publish() { # The stable commit, never the working copy, so unfinished work never reaches the phone.
  local commit
  commit=$(git -C $repo rev-parse -q --verify 'stable^{commit}') || { log "There is no commit tagged stable yet."; return 1 }
  [[ -r $repo/Config/Local.xcconfig ]] || { log "Config/Local.xcconfig with your team is missing."; return 1 }
  [[ -d $home/checkout/.git ]] || git clone -q --no-checkout $repo $home/checkout || return 1
  rm -f $home/stable
  git -C $home/checkout fetch -q --force $repo 'refs/tags/stable:refs/tags/stable' && git -C $home/checkout checkout -q --force --detach $commit || return 1
  cmp -s $repo/Config/Local.xcconfig $home/checkout/Config/Local.xcconfig || cp $repo/Config/Local.xcconfig $home/checkout/Config/ || return 1
  # Left over from the time when Rawly removed objects itself.
  rm -rf $home/checkout/Rawly/Models
  cp $here/{renew,xcode}.sh $home/ || return 1
  print $commit > $home/stable; stable=$commit
}
save_config() {
  local key
  { for key in ${(ko)ids}; do print "$key=$ids[$key]"; done; print "xcode=$DEVELOPER_DIR" } > $home/config
}

if [[ $mode == --setup ]]; then
  xcrun devicectl list devices --timeout 15 --json-output $home/devices.json >/dev/null 2>&1
  typeset -A found
  for i in {0..19}; do
    kind=$(plutil -extract result.devices.$i.hardwareProperties.deviceType raw $home/devices.json 2>/dev/null) || break
    # Simulators are listed too. They live on this Mac.
    [[ $(plutil -extract result.devices.$i.connectionProperties.transportType raw $home/devices.json 2>/dev/null) == sameMachine ]] && continue
    [[ $kind == (iPhone|iPad) ]] && found[${kind:l}]=$(plutil -extract result.devices.$i.identifier raw $home/devices.json)
  done
  rm -f $home/devices.json
  (( ${#found} )) || { print "No paired iPhone or iPad. Connect it by cable, tap Trust, and turn on Developer Mode."; exit 1 }
  ids=(${(kv)found}); save_config
  print "Saved: ${(kj:, :)found}"
  exit 0
fi
[[ $mode == (auto|--now|--build|--publish) ]] || { print "Unknown option $mode"; exit 1 }
if [[ $mode != auto && -n $repo ]]; then
  publish || { log "The stable version could not be prepared."; exit 1 }
  save_config
fi
[[ $mode == --publish ]] && { print "The automatic run now uses ${stable[1,8]}."; exit 0 }

# --- 2. Is a device there? ---
reachable=()
start=$EPOCHREALTIME
if [[ $mode != --build ]]; then
  (( ${#due} )) || { print "No device is set up. Run scripts/renew.sh --setup"; exit 1 }
  for device in $due; do
    if xcrun devicectl device info details --device $ids[$device] --timeout 10 >/dev/null 2>&1; then reachable+=$device; continue; fi
    read_state $device
    if (( state[expires] > 0 && state[expires] - EPOCHSECONDS < warn_before )); then
      notify "The app on your $device expires $(date_text $state[expires]). Bring it into the Wi-Fi."
      write_state $device
    fi
    [[ $mode == --now ]] && log "$device: not reachable ($(elapsed $start))"
  done
  (( ${#reachable} )) || exit 0
fi

# --- 3. Sign and install ---
product=$home/derived/Build/Products/Release-iphoneos/Rawly.app
expiration() { # Epoch seconds from the profile inside the signed app.
  local text
  security cms -D -i $product/embedded.mobileprovision -o $home/profile.plist 2>/dev/null || return 1
  text=$(plutil -extract ExpirationDate raw $home/profile.plist) || return 1
  TZ=UTC strftime -r '%Y-%m-%dT%H:%M:%SZ' $text
}
build() {
  xcodebuild -project $home/checkout/Rawly.xcodeproj -scheme Rawly -configuration Release -destination 'generic/platform=iOS' \
    -derivedDataPath $home/derived -allowProvisioningUpdates -quiet build > $home/build.log 2>&1
}
remove_own_profile() { # Only profiles for exactly this app identifier.
  local wanted=$(plutil -extract Entitlements.application-identifier raw $home/profile.plist 2>/dev/null) file name
  [[ -n $wanted && $wanted != *'*'* ]] || return 1
  for file in ~/Library/{Developer/Xcode/UserData,MobileDevice}/Provisioning\ Profiles/*.mobileprovision; do
    security cms -D -i $file -o $home/other.plist 2>/dev/null || continue
    name=$(plutil -extract Entitlements.application-identifier raw $home/other.plist 2>/dev/null)
    [[ $name == $wanted ]] && rm -f $file
  done
  rm -f $home/other.plist
}
prepare() {
  [[ -n $stable && -r $home/checkout/.git/HEAD && $(<$home/checkout/.git/HEAD) == $stable ]] && return 0
  log "The checkout does not match the stable version. Run scripts/renew.sh --publish"; return 1
}
sign() {
  prepare && build || return 1
  expires=$(expiration) || return 1
  # Xcode keeps using a profile that is still valid. Then drop it and try once more.
  if (( expires - EPOCHSECONDS <= renew_before )); then
    log "The profile was not extended. Trying with a fresh one."
    remove_own_profile && build && expires=$(expiration) || return 1
    (( expires - EPOCHSECONDS > renew_before )) || return 1
  fi
}

expires=0; rm -f $home/build.log
sign_start=$EPOCHREALTIME
if ! sign; then
  reason=$(grep -m1 'error:' $home/build.log 2>/dev/null)
  log "Signing failed: ${reason:-see $home/build.log}"
  for device in $reachable; do
    read_state $device
    (( state[failures] += 1 ))
    # 1 h, 2 h, 4 h ... at most a day, so Apple does not block the account.
    wait=$(( 3600 * 2 ** (state[failures] > 5 ? 5 : state[failures] - 1) )); (( wait > 86400 )) && wait=86400
    state[next_try]=$(( EPOCHSECONDS + wait ))
    notify "Signing failed. Open Xcode and check your account."
    write_state $device
  done
  exit 1
fi
log "Signed until $(date_text $expires) ($(elapsed $sign_start))"
[[ $mode == --build ]] && exit 0

result=0
for device in $reachable; do
  read_state $device
  install_start=$EPOCHREALTIME
  # Installs over the existing app. Never uninstall: that would delete the library and all edits.
  if xcrun devicectl device install app --device $ids[$device] --timeout 180 $product > $home/install.log 2>&1; then
    state=(expires $expires stable $stable failures 0 next_try 0 notified 0)
    log "$device: installed ($(elapsed $install_start)), whole run $(elapsed $start)"
  else
    state[next_try]=$(( EPOCHSECONDS + 1800 ))
    log "$device: install failed: $(grep -m1 -i error $home/install.log)"
    (( state[expires] > 0 && state[expires] - EPOCHSECONDS < warn_before )) && notify "The app on your $device could not be renewed and expires $(date_text $state[expires])."
    result=1
  fi
  write_state $device
done
exit $result
