#!/bin/bash
set -euo pipefail

cd tap
mkdir -p Casks
cat > Casks/windowrow.rb <<RUBY
cask "windowrow" do
  version "$VERSION"
  sha256 "$SHA256"

  url "https://github.com/timwehrle/WindowRow/releases/download/v#{version}/WindowRow-#{version}.dmg"
  name "Window Row"
  desc "Scrolling window manager"
  homepage "https://windowrow.com/"

  auto_updates true
  depends_on macos: ">= :sequoia"

  app "Window Row.app"
end
RUBY

ruby -c Casks/windowrow.rb
git add Casks/windowrow.rb
if git diff --cached --quiet; then exit 0; fi
git -c user.name="github-actions[bot]" -c user.email="41898282+github-actions[bot]@users.noreply.github.com" \
    commit -m "Update Window Row to $VERSION"
git push
