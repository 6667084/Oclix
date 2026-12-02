cask "oclix" do
  version "1.1.0"

  on_arm do
    url "https://github.com/6667084/Oclix/releases/download/v#{version}/Oclix-#{version}-arm64.dmg"
    sha256 "5bf736520bb20e33e3ece5d7dd3c2518e1e40d9e9c2e441235e322b0c330fff9"
  end

  on_intel do
    url "https://github.com/6667084/Oclix/releases/download/v#{version}/Oclix-#{version}-universal.dmg"
    sha256 "4bd16d23fc96baa530a00505580e06ba043c6573c91ab715ab594a4e419ed29d"
  end

  name "Oclix"
  desc "Native macOS OCR, visual translation, and Finder right-click manager"
  homepage "https://github.com/6667084/Oclix"

  depends_on macos: ">= :sequoia"

  app "Oclix.app"
  binary "#{appdir}/Oclix.app/Contents/MacOS/cli/oclix"

  zap trash: [
    "~/Library/Application Support/Oclix",
    "~/Library/Preferences/io.github.6667084.oclix.plist",
    "~/Library/Preferences/io.github.6667084.oclix.FinderSync.plist",
    "~/Library/Containers/io.github.6667084.oclix.FinderSync",
  ]
end
