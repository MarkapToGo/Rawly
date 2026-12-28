#!/bin/zsh
# Draws the pictures of the GitHub page: scripts/pictures/*.html becomes docs/pictures/*.png. Needs Google Chrome.
# The landscape is drawn too, so no personal photo is in the repository.
set -e
cd ${0:A:h}/..
mkdir -p docs/pictures
profile=$(mktemp -d); trap 'rm -rf $profile' EXIT
for picture in hero:760 features:2688 install:300; do
  "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --headless --user-data-dir=$profile --allow-file-access-from-files --hide-scrollbars \
    --force-device-scale-factor=2 --default-background-color=00000000 --window-size=1300,${picture#*:} \
    --screenshot=$PWD/docs/pictures/${picture%:*}.png file://$PWD/scripts/pictures/${picture%:*}.html 2>/dev/null
done
print "Drew docs/pictures"
