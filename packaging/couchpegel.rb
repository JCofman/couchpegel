class Couchpegel < Formula
  desc "Menu bar app for quieter action, louder dialogue and muted ads"
  homepage "https://github.com/JCofman/couchpegel"
  url "https://github.com/JCofman/couchpegel/archive/refs/tags/v0.3.0.tar.gz"
  sha256 "@SHA256@"
  license "MIT"

  depends_on arch: :arm64
  depends_on macos: :sonoma

  def install
    ENV["COUCHPEGEL_BUNDLE_ID"] = "io.github.jcofman.couchpegel"
    system "./build-mac.sh", "--no-sign"
    libexec.install "build/Couchpegel.app", "packaging/sign-mac.sh", "VERSION"
    inreplace "packaging/couchpegel", "@LIBEXEC@", opt_libexec
    bin.install "packaging/couchpegel"
  end

  def caveats
    <<~EOS
      To finish the installation or an update, and to open the app, run:
        couchpegel
      It puts Couchpegel into ~/Applications. After that, open it like any other app.

      Before you uninstall it with brew, run:
        couchpegel uninstall
    EOS
  end

  test do
    assert_match version.to_s, shell_output("#{bin}/couchpegel --version")
  end
end
