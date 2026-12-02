cask "oclix" do
  version "1.0.0"

  on_arm do
    url "https://github.com/6667084/Oclix/releases/download/v#{version}/Oclix-#{version}-arm64.dmg"
    sha256 "a8fc59ea54e41e0e2ad195f4890c0b2d7020d89aed08d9868ff22feed44ff440"
  end

  on_intel do
    url "https://github.com/6667084/Oclix/releases/download/v#{version}/Oclix-#{version}-universal.dmg"
    sha256 "1017874c5d6da3cc5f192ed0cac4627ead1ac1638300aedefccf6e87753f2fc8"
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
  ]
end
