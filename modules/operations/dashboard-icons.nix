# Application logos served by Homepage itself, so that opening the dashboard
# contacts no icon network and works without internet access.
{
  lib,
  fetchFromGitHub,
  runCommand,
}:
let
  # Every icon the service catalog names, then common devices and services that
  # hosts add as external cards.
  logos = [
    "actual-budget"
    "adguard-home"
    "audiobookshelf"
    "authelia"
    "autobrr"
    "bazarr"
    "cross-seed"
    "flaresolverr"
    "freshrss"
    "gatus"
    "homebridge"
    "immich"
    "jellyfin"
    "jellyseerr"
    "karakeep"
    "kavita"
    "keycloak"
    "komga"
    "lidarr"
    "maintainerr"
    "mealie"
    "miniflux"
    "navidrome"
    "nzbget"
    "paperless-ngx"
    "pinchflat"
    "plex"
    "prowlarr"
    "qbittorrent"
    "radarr"
    "radicale"
    "sabnzbd"
    "scrutiny"
    "scrypted"
    "seerr"
    "shelfmark"
    "slskd"
    "sonarr"
    "stirling-pdf"
    "syncthing"
    "unpackerr"
    "vaultwarden"

    "cloudflare"
    "forgejo"
    "github"
    "grafana"
    "home-assistant"
    "nextcloud"
    "pi-hole"
    "proxmox"
    "raspberry-pi"
    "router"
    "synology"
    "tailscale"
    "truenas"
    "unifi"
  ];
  symbols = [
    "book-search"
    "hanger"
    "shield-check-outline"
  ];
  logoSource = fetchFromGitHub {
    owner = "homarr-labs";
    repo = "dashboard-icons";
    rev = "a3b1928ca23eb004d33577c7473474aeb0d58bef";
    nonConeMode = true;
    sparseCheckout = [ "/LICENSE" ] ++ map (name: "/webp/${name}.webp") logos;
    hash = "sha256-D17SokdBNTkMn65AMx8FfPjrzCePlxXZjChIpyQYV6k=";
  };
  symbolSource = fetchFromGitHub {
    owner = "Templarian";
    repo = "MaterialDesign-SVG";
    tag = "v7.4.47";
    nonConeMode = true;
    sparseCheckout = [ "/LICENSE" ] ++ map (name: "/svg/${name}.svg") symbols;
    hash = "sha256-KjNwbx2OGlxS93ddnAn/HSbBAFYZ7/DvSS6TRORCxj8=";
  };
in
{
  # Homepage icon name to the path that serves it.
  paths =
    lib.genAttrs logos (name: "/icons/${name}.webp")
    // lib.genAttrs (map (name: "mdi-${name}") symbols) (name: "/icons/${name}.svg");

  # Logos of a single colour vanish on a background like it.
  css =
    let
      images = lib.concatMapStringsSep ", " (name: "img[src=\"/icons/${name}.webp\"]");
    in
    ''
      .dark :is(${
        images [
          "github"
          "miniflux"
          "tailscale"
          "vaultwarden"
        ]
      }),
      html:not(.dark) :is(${
        images [
          "karakeep"
          "synology"
        ]
      }) { filter: invert(1); }
    '';

  # Homepage serves this directory at its root. The logos join the files of the
  # packaged application, which keeps the cached build usable as it is.
  publicDirectory =
    homepage:
    runCommand "homepage-public" { } ''
      cp -r --no-preserve=mode ${homepage}/share/homepage/public "$out"
      mkdir -p "$out/icons"
      cp ${logoSource}/webp/*.webp "$out/icons/"
      cp ${logoSource}/LICENSE "$out/icons/LICENSE-dashboard-icons"
      cp ${symbolSource}/LICENSE "$out/icons/LICENSE-material-design-icons"
      # Symbols are drawn in black. A mid grey reads on light and dark themes.
      for symbol in ${symbolSource}/svg/*.svg; do
        sed 's/<path /<path fill="#7c8ba1" /' "$symbol" > "$out/icons/mdi-$(basename "$symbol")"
      done
    '';
}
