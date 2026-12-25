# typed: true
# frozen_string_literal: true

# The stable cask's template. The publish job (release_macos.yml) derives the
# beta channel's cask from it: the token takes the beta suffix and
# conflicts_with names this cask instead. edamame_app's
# tools/promote_release.sh makes the inverse change at promotion, so keep
# those two lines in the shape both steps match.

cask "edamame-helper" do
  version "2.3.5"
  sha256 "b0569097fa4b435ebec7c02d4e4a02ead0b064123edfd32e63c94e46c01475d7"

  url "https://github.com/edamametechnologies/edamame_helper/releases/download/v#{version}/edamame-helper-macos-#{version}.pkg"
  name "EDAMAME Helper"
  desc "This is the open source helper for the EDAMAME Security application"
  homepage "https://github.com/edamametechnologies/edamame_helper"

  conflicts_with cask: "edamame-helper@beta"

  pkg "edamame-helper-macos-#{version}.pkg"

  uninstall script: {
    executable: "/Library/Application Support/EDAMAME/EDAMAME-Helper/uninstall.sh",
    sudo:       true,
  }

  caveats <<~EOS
    This application requires admin privileges to install and uninstall.
    The package installs an app-like helper bundle with an embedded Endpoint
    Security provisioning profile and registers a LaunchDaemon that points into
    that bundle.
  EOS
end
