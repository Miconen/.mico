{
  pkgs,
  lib,
  config,
  ...
}:
let
  # The one setting: sites are http://<name>.${domain}. Cloudflare DNS has a
  # wildcard *.${domain} -> the Windows host's LAN IP. Under its own "lan."
  # label, so it can't collide with the domain's real subdomains.
  domain = "lan.miconen.dev";

  mico-waker = pkgs.rustPlatform.buildRustPackage {
    pname = "mico-waker";
    version = "0.1.0";
    src = lib.fileset.toSource {
      root = ../tools/mico-waker;
      fileset = lib.fileset.unions [
        ../tools/mico-waker/Cargo.toml
        ../tools/mico-waker/Cargo.lock
        ../tools/mico-waker/src
      ];
    };
    cargoLock.lockFile = ../tools/mico-waker/Cargo.lock;
    meta.mainProgram = "mico-waker";
  };

  # Wildcard cert for *.${domain} via Cloudflare DNS-01 (.dev is HSTS
  # preloaded: browsers refuse plain http). Bump the version with the hash;
  # get the new hash by building with lib.fakeHash.
  caddy = pkgs.caddy.withPlugins {
    plugins = [ "github.com/caddy-dns/cloudflare@v0.2.4" ];
    hash = "sha256-rpvV/CHi6aqTqJbMtoSDuOUIENkhOdXwbOiXtOkJEmw=";
  };

  home = config.home.homeDirectory;
  env = [ "MICO_SITES_DOMAIN=${domain}" ];
  caddyfile = "${config.xdg.stateHome}/mico/Caddyfile";
in
{
  # On-demand dev sites (`mico subdomain`, tools/mico-waker). Caddy on :443
  # proxies <name>.${domain} to the site's fixed port; while that is down it
  # falls back to mico-waker, which starts the site. :80 only redirects.
  # Binding them as a user needs net.ipv4.ip_unprivileged_port_start=80
  # (bootstrap.sh installs it). The Cloudflare token (Zone > DNS > Edit) goes
  # in ~/.config/mico/cloudflare.env as CLOUDFLARE_API_TOKEN=...

  home.packages = [
    mico-waker
    caddy
  ];

  home.sessionVariables.MICO_SITES_DOMAIN = domain;

  systemd.user.services = {
    mico-waker = {
      Unit.Description = "Starts mico dev sites on first visit";
      Service = {
        ExecStart = "${lib.getExe mico-waker} serve";
        Environment = env ++ [
          # Site commands run with this PATH: mise shims pick each project's
          # tool versions from its directory.
          "PATH=${
            lib.concatStringsSep ":" [
              "${home}/.local/share/mise/shims"
              "${home}/.local/bin"
              "${home}/.cargo/bin"
              "${home}/go/bin"
              "${home}/.nix-profile/bin"
              "/nix/var/nix/profiles/default/bin"
              "${lib.makeBinPath [
                pkgs.passt
                caddy
              ]}"
              "/usr/local/bin"
              "/usr/bin"
              "/bin"
            ]
          }"
        ];
        # Default KillMode=control-group: stopping the daemon stops its sites.
        Restart = "on-failure";
      };
      Install.WantedBy = [ "default.target" ];
    };

    mico-caddy = {
      Unit = {
        Description = "Caddy for mico dev sites (*.${domain})";
        After = [ "mico-waker.service" ];
      };
      Service = {
        Environment = env;
        # "-": a missing file is reported by ExecStartPre, by name.
        EnvironmentFile = "-${config.xdg.configHome}/mico/cloudflare.env";
        # Regenerates the Caddyfile from ~/.config/mico/sites.tsv first, and
        # exits 78 if there's no token: fail once, don't retry forever.
        ExecStartPre = "${lib.getExe mico-waker} caddyfile";
        ExecStart = "${lib.getExe caddy} run --adapter caddyfile --config ${caddyfile}";
        ExecReload = "${lib.getExe caddy} reload --adapter caddyfile --config ${caddyfile}";
        Restart = "on-failure";
        RestartSec = 5;
        RestartPreventExitStatus = 78;
      };
      Install.WantedBy = [ "default.target" ];
    };
  };
}
