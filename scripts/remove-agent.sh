#!/bin/zsh
launchctl bootout gui/$UID/app.rawly.renew 2>/dev/null
rm -f ~/Library/LaunchAgents/app.rawly.renew.plist
print "Removed. The app on your devices stays as it is."
