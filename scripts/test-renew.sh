#!/bin/zsh
# Tests every path of renew.sh with stand-ins for Apple's tools. Touches no device, account, profile or LaunchAgent.
zmodload zsh/datetime
root=$(mktemp -d); trap 'rm -rf $root' EXIT
mkdir -p $root/repo/scripts $root/repo/Config $root/bin $root/user
cp ${0:A:h}/{renew,xcode}.sh $root/repo/scripts/
cd $root/repo; print x > Config/Local.xcconfig; print y > Config/App.xcconfig; print Config/Local.xcconfig > .gitignore; print .renew >> .gitignore
git init -q -b main; git add -A; git -c user.name=t -c user.email=t@example.invalid commit -qm one; git tag stable
export HOME=$root/user DEVELOPER_DIR=/fake CALLS=$root/calls DAYS=$root/days REACH=$root/reach SIGN=$root/sign
stub() { print -r -- "#!/bin/zsh
$2" > $root/bin/$1; chmod +x $root/bin/$1 }
stub xcrun 'print "xcrun $*" >> $CALLS; [[ $* == *"info details"* ]] && { [[ -e $REACH ]]; exit }; exit 0'
stub xcodebuild 'print xcodebuild >> $CALLS; [[ -e $SIGN ]] || { print "error: no account"; exit 65 }
while [[ $1 != -derivedDataPath ]]; do shift; done; app=$2/Build/Products/Release-iphoneos/Rawly.app; mkdir -p $app
[[ -e $HOME/Library/MobileDevice/"Provisioning Profiles"/own.mobileprovision ]] && d=1 || d=$(<$DAYS); print $d > $app/embedded.mobileprovision'
stub security 'while [[ $1 != -i ]]; do shift; done; in=$2; out=$4; zmodload zsh/datetime
id=T.app; [[ $in == *other* ]] && id=T.other
print "{\"ExpirationDate\":\"$(TZ=UTC strftime %FT%TZ $((EPOCHSECONDS + 86400 * $(<$in))))\",\"Entitlements\":{\"application-identifier\":\"$id\"}}" > $out'
stub plutil 'key=$2; file=$4; [[ $key == ExpirationDate ]] && sed -E "s/.*ExpirationDate\":\"([^\"]*).*/\1/" $file || sed -E "s/.*identifier\":\"([^\"]*).*/\1/" $file'
stub osascript 'print notify >> $CALLS'
path=($root/bin $path); rehash
r="$HOME/Library/Application Support/app.rawly.renew"; mkdir -p $r; print iphone=ID > $r/config
failed=0
check() { if eval "$2"; then print "ok    $1"; else print "WRONG $1"; failed=1; fi }
run() { : > $CALLS; zsh scripts/renew.sh "$@" > $root/out 2>&1; code=$? }
# Like the LaunchAgent: the copy, with the project out of reach.
agent() { : > $CALLS; mv $root/repo $root/away; (cd /; zsh $r/renew.sh > $root/out 2>&1); code=$?; mv $root/away $root/repo; cd $root/repo }
state() { print "expires=$((EPOCHSECONDS + $1 * 3600))\nstable=$(git rev-parse stable)\nfailures=0\nnext_try=0\nnotified=0" > $r/state-iphone }
value() { sed -n "s/^$1=//p" $r/state-iphone }
print 7 > $DAYS

run --publish; check "publishes script, checkout and settings" '[[ $code == 0 && -e $r/renew.sh && -e $r/checkout/Config/Local.xcconfig && $(<$r/stable) == $(git rev-parse stable) ]]'
check "keeps the device when publishing" 'grep -qx iphone=ID $r/config'
state 120; run; check "5 days left: no tool is started" '[[ $code == 0 && ! -s $CALLS ]]'
state 90; run; check "due, phone away: only looks for the phone" '[[ $code == 0 && $(grep -c . $CALLS) == 1 ]]'
state 40; run; check "under 2 days, phone away: notifies" 'grep -q notify $CALLS'
run; check "notifies only once a day" '! grep -q notify $CALLS'
touch $REACH
state 90; run; check "signing error: notifies and waits an hour" '[[ $code == 1 && $(value failures) == 1 ]] && (( $(value next_try) - EPOCHSECONDS > 3500 )) && grep -q notify $CALLS'
run; check "no new try during the wait" '[[ ! -s $CALLS ]]'
run --now; check "but a run by hand tries at once" 'grep -q xcodebuild $CALLS'
touch $SIGN
state 90; agent; check "due: the copy installs without the project" '[[ $code == 0 ]] && grep -q "install app" $CALLS && (( $(value expires) - EPOCHSECONDS > 6 * 86400 ))'
state 90; run; check "due and reachable: installs and saves the new date" '[[ $code == 0 ]] && grep -q "install app" $CALLS && (( $(value expires) - EPOCHSECONDS > 6 * 86400 ))'
run; check "nothing to do afterwards" '[[ ! -s $CALLS ]]'
stub xcode-select 'print /Fake.app/Contents/Developer'
state 90; ( unset DEVELOPER_DIR; zsh scripts/renew.sh > $root/out 2>&1 ); check "works without DEVELOPER_DIR, like in a LaunchAgent" '(( $(value expires) - EPOCHSECONDS > 6 * 86400 ))'
p=$HOME/Library/MobileDevice/"Provisioning Profiles"; mkdir -p $p; print 1 > $p/own.mobileprovision; print 1 > $p/other.mobileprovision
state 90; run; check "old profile: removes only its own and signs again" '[[ $code == 0 && $(grep -c xcodebuild $CALLS) == 2 && ! -e $p/own.mobileprovision && -e $p/other.mobileprovision ]]'
print two > new; git add new; git -c user.name=t -c user.email=t@example.invalid commit -qm two
run; check "a commit without the tag changes nothing" '[[ ! -s $CALLS ]]'
git tag -f stable >/dev/null; run --publish; agent; check "a new stable version is installed" 'grep -q "install app" $CALLS && [[ -e $r/checkout/new ]]'
git pack-refs --all; run --publish; run; check "reads packed tags" '[[ ! -s $CALLS ]]'
print wrong > $r/stable; state 90; agent; check "a mismatched checkout is never installed" '! grep -q "install app" $CALLS'; run --publish
mkdir $r/lock; print $$ > $r/lock/pid; run --now; check "a second run stops at the lock" '! grep -q xcodebuild $CALLS'
print 999999 > $r/lock/pid; run --now; check "a stale lock is replaced" 'grep -q "install app" $CALLS && [[ ! -d $r/lock ]]'
run --status; check "status shows the days left" 'grep -q "iphone: expires .* [67] days left" $root/out'
check "never uninstalls" '! grep -q "xcrun.*uninstall" scripts/renew.sh'
state 120; t=$EPOCHREALTIME; for i in {1..20}; do zsh $r/renew.sh; done; printf 'nothing to do: %.4f s per run\n' $(( (EPOCHREALTIME - t) / 20 ))
exit $failed
