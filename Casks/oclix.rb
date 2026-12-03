cask "oclix" do
  version "1.5.0"

  on_arm do
    url "https://github.com/6667084/Oclix/releases/download/v#{version}/Oclix-#{version}-arm64.dmg"
    sha256 "0a83787e7a3152aed39538eab6488df4795a3ec526f0587d07953ebba672f387"
  end

  on_intel do
    url "https://github.com/6667084/Oclix/releases/download/v#{version}/Oclix-#{version}-universal.dmg"
    sha256 "2615bf8752fb01c48605147f15bca4a36a2b12cc42ac61e83008249d87e67991"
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
