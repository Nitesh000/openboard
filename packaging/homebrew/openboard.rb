# Homebrew cask for OpenBoard (Mac).
#
# Source of truth: packaging/homebrew/openboard.rb. The release workflow
# (.github/workflows/release.yml, job `homebrew`) fills in `version` and `sha256`
# and copies this file to github.com/Nitesh000/homebrew-tap as Casks/openboard.rb.
#
#   brew install --cask nitesh000/tap/openboard
cask "openboard" do
  version "0.0.0"
  sha256 "0000000000000000000000000000000000000000000000000000000000000000"

  url "https://github.com/Nitesh000/openboard/releases/download/v#{version}/OpenBoard-#{version}.dmg",
      verified: "github.com/Nitesh000/openboard/"
  name "OpenBoard"
  desc "Local project manager with Kanban, List and Calendar views and an agent CLI"
  homepage "https://github.com/Nitesh000/openboard"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on arch: :arm64
  depends_on macos: ">= :sequoia"

  app "OpenBoard.app"
  # The agent command (`openboard`, also `openboard mcp`) is the app's own executable started
  # under that name; Contents/Helpers/openboard links to it.
  binary "#{appdir}/OpenBoard.app/Contents/Helpers/openboard"

  uninstall quit: "com.igorsyrbu.openboard"

  zap trash: [
    "~/Library/Application Support/OpenBoard",
    "~/Library/Preferences/com.igorsyrbu.openboard.plist",
  ]

  caveats <<~EOS
    OpenBoard isn't notarized. The first time you open it, macOS says it can't check the
    developer: open System Settings › Privacy & Security and click Open Anyway. Once is enough.
  EOS
end
