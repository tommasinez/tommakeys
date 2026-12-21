class Tommakeys < Formula
  desc "Control an external monitor with the Mac's volume and brightness keys"
  homepage "https://github.com/tommasinez/tommakeys"
  url "https://github.com/tommasinez/tommakeys/archive/refs/tags/v1.1.0.tar.gz"
  sha256 "4398d17c79276bef3321bffb2d4e79aa95187ae8d5379410a91d30d6c12f10f2"
  license "MIT"

  depends_on arch: :arm64
  depends_on :macos

  def install
    system "make", "install", "PREFIX=#{prefix}"
  end

  service do
    run opt_bin/"tommakeys"
    keep_alive true
    process_type :interactive
    log_path var/"log/tommakeys.log"
    error_log_path var/"log/tommakeys.log"
  end

  def caveats
    <<~EOS
      Start tommakeys now and at every login:
        brew services start tommakeys

      Then allow it in System Settings > Privacy & Security > Accessibility.
      After an upgrade macOS may ask for this permission again.
    EOS
  end

  test do
    assert_match version.to_s, shell_output("#{bin}/tommakeys --version")
  end
end
