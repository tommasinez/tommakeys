class Tommakeys < Formula
  desc "Control an external monitor with the Mac's volume and brightness keys"
  homepage "https://github.com/tommasinez/tommakeys"
  url "https://github.com/tommasinez/tommakeys/archive/refs/tags/v1.3.0.tar.gz"
  sha256 "ef4b15fecf95701c124ca9283fe99c5c6a97106f430696d27e1a0e0ecc27c646"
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
