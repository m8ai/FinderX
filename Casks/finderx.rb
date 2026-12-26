cask "finderx" do
  version "0.7"
  sha256 "2b5da3f2345f675c42ebca2fc67e72f307822119ba191c29de5ecbe68f363254"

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
