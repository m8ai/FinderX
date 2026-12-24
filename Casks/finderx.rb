cask "finderx" do
  version "0.6.1"
  sha256 "d915203e908330bd75a84c6fc1ce7e942e8c2c6cf62e0263e8a5cb1d3ccd94ea"

  url "https://github.com/m8ai/FinderX/releases/download/v#{version}/FinderX-#{version}.dmg"
  name "FinderX"
  desc "Lightweight file manager in the style of the Windows 11 Explorer"
  homepage "https://github.com/m8ai/FinderX"

  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "FinderX.app"

  # Bewusst ohne "uninstall quit:": brew upgrade würde FinderX sonst mitten in einem Kopiervorgang beenden.

  zap trash: "~/Library/Preferences/local.finderx.plist"

  caveats <<~EOS
    FinderX ist nicht von Apple notarisiert. Blockiert macOS den ersten Start:
    Systemeinstellungen → Datenschutz & Sicherheit → „Dennoch öffnen“.
  EOS
end
