# Finds Xcode even when the command line tools are selected. Set DEVELOPER_DIR to choose one yourself.
if [[ -z "${DEVELOPER_DIR:-}" ]]; then
  selected=$(xcode-select -p 2>/dev/null)
  if [[ "$selected" == *.app/Contents/Developer ]]; then
    export DEVELOPER_DIR=$selected
  else
    app=$(mdfind "kMDItemCFBundleIdentifier == 'com.apple.dt.Xcode'" | head -1)
    [[ -n "$app" ]] || { print -u2 "Xcode was not found."; exit 1; }
    export DEVELOPER_DIR="$app/Contents/Developer"
  fi
fi
