#!/bin/zsh
# Starts renew.sh every 30 minutes in my user session. No process stays in memory.
set -e
home=~/Library/"Application Support"/app.rawly.renew; script=$home/renew.sh; plist=~/Library/LaunchAgents/app.rawly.renew.plist
${0:A:h}/renew.sh --publish
mkdir -p ~/Library/LaunchAgents
rm -f $plist
plutil -create xml1 $plist
plutil -insert Label -string app.rawly.renew $plist
plutil -insert ProgramArguments -array $plist
plutil -insert ProgramArguments.0 -string /bin/zsh $plist
plutil -insert ProgramArguments.1 -string $script $plist
plutil -insert StartInterval -integer 1800 $plist
plutil -insert RunAtLoad -bool true $plist
plutil -insert ProcessType -string Background $plist
plutil -insert LowPriorityIO -bool true $plist
plutil -insert Nice -integer 10 $plist
plutil -insert StandardErrorPath -string $home/agent-errors.log $plist
plutil -insert LimitLoadToSessionType -string Aqua $plist
launchctl bootout gui/$UID/app.rawly.renew 2>/dev/null || true
launchctl bootstrap gui/$UID $plist
print "Installed. Check it with: scripts/renew.sh --status"
