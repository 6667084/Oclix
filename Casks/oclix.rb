cask "oclix" do
  version "1.3.0"

  on_arm do
    url "https://github.com/6667084/Oclix/releases/download/v#{version}/Oclix-#{version}-arm64.dmg"
    sha256 "e82e9e82d744428efc90c8b1bdff816ec7760020dc8af4cd140cf46fbabaa6d5"
  end

  on_intel do
    url "https://github.com/6667084/Oclix/releases/download/v#{version}/Oclix-#{version}-universal.dmg"
    sha256 "a96d521f7840e45cd06cfb44d5647ce5407785837c3cbfe2d9c1b31ae4549e5f"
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
