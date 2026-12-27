{
  config,
  lib,
  ...
}:
{
  # Arch laptop. pacman owns everything GUI/system; this file is CLI config the
  # WSL host shouldn't get.

  xdg.configFile."kitty/kitty.conf".source = ../config/kitty/kitty.conf;

  # Syncthing: laptop <-> phone <-> Windows desktop.
  # Pairing is declarative: anything accepted in the web UI is deleted on the
  # next switch. The local device needn't be listed; Syncthing adds it itself.
  services.syncthing = {
    enable = true;

    overrideDevices = true;
    overrideFolders = true;

    # Localhost only, so no GUI password (no secret in this public repo).
    guiAddress = "127.0.0.1:8384";

    settings = {
      options = {
        urAccepted = -1;
        # Low-RAM laptop; scan one folder at a time to cap peak memory.
        maxFolderConcurrency = 1;
      };

      # Device IDs are public keys. Shared with the Windows side
      # (windows/syncthing.json); every device but this one.
      devices = lib.mapAttrs (_: id: { inherit id; }) (
        removeAttrs (lib.importJSON ../config/syncthing/devices.json) [ "laptop" ]
      );

      # trashcan versioning only protects against deletions made by OTHER devices.
      folders = {
        shared = {
          id = "shared";
          path = "${config.home.homeDirectory}/Sync";
          devices = [
            "phone"
            "desktop"
          ];
          type = "sendreceive";
          versioning = {
            type = "trashcan";
            params.cleanoutDays = "30";
          };
        };
      }
      # Emulation (windows/syncthing.json): ROMs and BIOS from the desktop.
      # The Switch subfolders are their own folders (kept off the phone), so
      # the parents ignore them (.stignore below).
      // lib.mapAttrs
        (id: rel: {
          inherit id;
          path = "${config.home.homeDirectory}/Games/Emulation/${rel}";
          devices = [ "desktop" ] ++ lib.optional (!lib.hasSuffix "Switch" rel) "phone";
          type = "sendreceive";
          # A copy, not a backup, without this: a delete on the desktop would
          # delete here too. Deleted/replaced files are kept in .stversions.
          versioning = {
            type = "trashcan";
            params.cleanoutDays = "90";
          };
        })
        {
          games-roms = "ROMs";
          games-roms-switch = "ROMs/Switch";
          games-bios = "BIOS";
          games-bios-switch = "BIOS/Switch";
        };
    };
  };
  home.file."Games/Emulation/ROMs/.stignore".text = "/Switch\n";
  home.file."Games/Emulation/BIOS/.stignore".text = "/Switch\n";
}
