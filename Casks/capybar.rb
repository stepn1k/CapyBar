# Homebrew cask. This repository is its own tap:
#   brew tap stepn1k/capybar https://github.com/stepn1k/CapyBar
#   brew install --cask stepn1k/capybar/capybar
# The release workflow (.github/workflows/release.yml) sets version and sha256 on
# every release; don't edit them by hand.
cask "capybar" do
  version "0.11.0"
  sha256 "691b7c5088e1cf0fc67e1a3f2fe08dd06b1155e7b536907f87c576b8e5c87894"

  url "https://github.com/stepn1k/CapyBar/releases/download/v#{version}/CapyBar.zip"
  name "CapyBar"
  desc "Lightweight menu bar manager"
  homepage "https://github.com/stepn1k/CapyBar"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on macos: :golden_gate

  app "CapyBar.app"

  uninstall quit: "app.capybar.CapyBar"

  zap trash: [
    "~/Library/Caches/app.capybar.CapyBar",
    "~/Library/HTTPStorages/app.capybar.CapyBar",
    "~/Library/Preferences/app.capybar.CapyBar.plist",
  ]

  caveats <<~EOS
    CapyBar hides icons only when it runs from /Applications, so don't install it
    with a custom --appdir. Follow its steps to grant access.
  EOS
end
