cask "oclix" do
  version "1.4.3"

  on_arm do
    url "https://github.com/6667084/Oclix/releases/download/v#{version}/Oclix-#{version}-arm64.dmg"
    sha256 "e849b67309ca72d64452eb619255995a9ee9646027fcd8d0c46799ad01812993"
  end

  on_intel do
    url "https://github.com/6667084/Oclix/releases/download/v#{version}/Oclix-#{version}-universal.dmg"
    sha256 "a483bbb4b387d610d2cee9474e871ff5c1ae3d4af2ada457f10280cb36f31d17"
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
