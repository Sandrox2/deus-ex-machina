#!/bin/bash
# The only production install path. Never compile a loose source file into an installed bundle.
set -euo pipefail
cd "$(dirname "$0")/.."
fail() { echo "$*" >&2; exit 1; }
case "$(git remote get-url origin)" in
  https://github.com/Sandrox2/deus-ex-machina|https://github.com/Sandrox2/deus-ex-machina.git|git@github.com:Sandrox2/deus-ex-machina.git) ;;
  *) fail 'Unexpected origin.' ;;
esac
test "$(git branch --show-current)" = main || fail 'Release from main only.'
test -z "$(git status --porcelain)" || fail 'Local changes present. Review and publish them first.'
git fetch origin main
sha=$(git rev-parse HEAD)
test "$sha" = "$(git rev-parse origin/main)" && test "$sha" = "$(git rev-parse FETCH_HEAD)" || fail 'Local and remote main differ. Sync before releasing.'
mkdir -p build "$HOME/Applications"
lock="$(git rev-parse --git-dir)/voce-install.lock"
mkdir "$lock" || fail 'Another install is in progress.'
trap 'rmdir "$lock"' EXIT
python3 scripts/setup.py --check-installed
python3 -m unittest discover -s tests -q
scripts/test-mac.sh
osacompile -o build/Launch.scpt macos/Voce/Terminal.applescript
scripts/build-mac.sh | tee build/latest-release.txt
app=$(sed -n 's/^Built //p' build/latest-release.txt)
test "$(plutil -extract GitCommit raw "$app/Contents/Info.plist")" = "$sha" || fail 'Build provenance changed.'
test -z "$(git status --porcelain)" && test "$(git rev-parse HEAD)" = "$sha" || fail 'Checkout changed during compilation.'
test "$(git ls-remote origin refs/heads/main | cut -f1)" = "$sha" || fail 'Remote advanced. Rebuild.'
installed="$HOME/Applications/Voce.app"
test ! -L "$installed" || fail 'Unexpected symlink for Voce.app.'
stage=$(mktemp -d "$HOME/Applications/.voce-stage.XXXXXXXX")
mv "$app" "$stage/Voce.app"
codesign --verify --strict "$stage/Voce.app"
receipt=$(git rev-parse --git-path voce-release.sha256)
shasum -a 256 "$stage/Voce.app/Contents/MacOS/Voce" | cut -d' ' -f1 > "$stage/receipt"
if [[ -e "$installed" ]]; then
    test "$(plutil -extract CFBundleIdentifier raw "$installed/Contents/Info.plist")" = com.lemons.voce || fail 'Unrelated application at destination.'
    mkdir -p "$HOME/Archivio"
    backup=$(mktemp -d "$HOME/Archivio/Voce-$(date +%Y%m%d-%H%M%S).XXXXXXXX")
    mv "$installed" "$backup/Voce.app.rollback"
    echo "Rollback: $backup/Voce.app.rollback"
fi
if ! mv "$stage/Voce.app" "$installed"; then
    if [[ -n "${backup:-}" ]]; then mv "$backup/Voce.app.rollback" "$installed"; fi
    fail 'Install failed.'
fi
mv "$stage/receipt" "$receipt"
rmdir "$stage"
python3 scripts/version.py
echo 'Installed on disk. Quit and reopen the app to change a running version.'
