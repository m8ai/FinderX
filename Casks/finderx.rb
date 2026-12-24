cask "finderx" do
  version "0.6.2"
  sha256 "8474c3720f7c202b3f68f9f90e429d66dc5f6eada2e5c49b3ad594fb935f2b03"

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
